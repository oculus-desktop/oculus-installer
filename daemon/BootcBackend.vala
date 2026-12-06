/*
 * Copyright 2021 elementary, Inc.
 * Copyright 2026 Oculus Desktop Project
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

/**
 * Installer backend for Oculus Desktop. It partitions (and optionally LUKS2-encrypts) the target
 * disk, mounts it at /mnt/sysroot and downloads the release stream image from the registry and deploys it
 * with `bootc install to-filesystem`, leaving the installed system tracking that same image.
 */
[DBus (name = "com.oculusdesktop.InstallerDaemon")]
public class InstallerDaemon.BootcBackend : GLib.Object {
    public signal void on_log_message (InstallerDaemon.LogLevel level, string message);
    public signal void on_status (InstallerDaemon.Status status);
    public signal void on_error (InstallerDaemon.Error error);

    private const string POLKIT_ACTION = "com.oculusdesktop.installer.install";
    private const string SYSROOT = "/mnt/sysroot";
    private const string SCRATCH_DIR = "/run/oculus-installer/scratch";
    // The image is pulled onto this trailing partition while it is deployed (podman stores the layers there, and
    // the live system's RAM is far too small). It must hold the uncompressed layers plus podman's staging copies.
    // Once the install succeeded the partition is deleted and the root partition grows into the space, so the
    // size only matters while installing. Swap is zram (zram-generator-defaults in the os-image), as on Fedora
    // Workstation. Measured with os-image:latest (Dec 2026): 4.2 GB compressed, 9.7 GB unpacked; the pull peaked at
    // 12.3 GiB on a host and 13.7 GiB on the ext4 scratch in a VM (the old 12 GiB partition ran out), so 24 GiB leaves room for growth.
    private const uint64 SCRATCH_MIB = 24576;
    private const uint64 ROOT_MIN_MIB = 16384;
    // Custom layouts use their swap partition as scratch. The measured pull peak is 12.3 GiB (see above); require
    // some headroom, and refuse to start a download that cannot fit.
    // Observed in a 4 GB VM (Dec 2026): the pull peaked at 13.7 GiB of the scratch partition.
    private const uint64 CUSTOM_SCRATCH_MIN_MIB = 20480;
    private const uint64 PULL_PEAK_MIB = 16384;
    private const string IMGREF_FILE = "/usr/lib/oculus-installer/imgref";
    private string? scratch_part = null;
    private string? layout_disk = null;
    private string? layout_root_part = null;
    private string? layout_root_device = null;
    // Set once the partition table was rewritten: scratch_part no longer exists, so it must not be touched again
    private bool table_rewritten = false;
    // Needed to resize the unlocked LUKS container after the install; kept in memory only and cleared in cleanup()
    private string? layout_password = null;
    private const string ROOT_MAPPER = "oculus-root";
    private const string DEMO_MODE_FILE = "/run/oculus-live/demo-mode";
    private const uint64 EFI_MIB = 512;
    private const uint64 BOOT_MIB = 1024;

    private bool installing = false;
    private string[] opened_mappers = {};

    // ------------------------------------------------------------------ D-Bus API

    public InstallerDaemon.PartitionTable bootloader_detect () throws GLib.Error {
        if (GLib.FileUtils.test ("/sys/firmware/efi", GLib.FileTest.IS_DIR)) {
            return InstallerDaemon.PartitionTable.GPT;
        }

        return InstallerDaemon.PartitionTable.MSDOS;
    }

    public uint64 get_minimum_disk_size () throws GLib.Error {
        // ESP + /boot + the temporary scratch partition + a root that can hold the deployed image
        uint64 mib = EFI_MIB + BOOT_MIB + SCRATCH_MIB + ROOT_MIN_MIB;
        return mib * 1024 * 1024;
    }

    public DiskInfo get_disks (bool get_partitions = false) throws GLib.Error {
        string output;
        run_checked ({ "lsblk", "--json", "--bytes", "--tree", "--output", Lsblk.COLUMNS }, null, out output);
        var info = Lsblk.parse (output, get_partitions);

        // Identify operating systems already installed on the partitions (read-only; never while installing)
        if (get_partitions && !installing) {
            for (int d = 0; d < info.physical_disks.length; d++) {
                for (int p = 0; p < info.physical_disks[d].partitions.length; p++) {
                    detect_os (ref info.physical_disks[d].partitions[p]);
                }
            }
        }

        return info;
    }

    // ------------------------------------------------------------------ OS detection

    /**
     * Mounts the partition read-only in a private directory and fills in os_id/os_name/os_id_like from the
     * os-release of an existing installation (plain root, Fedora/Ubuntu btrfs subvolume layouts, ostree/bootc
     * deployments) or recognizes Windows on NTFS. Failures are never fatal: the partition just stays unlabeled.
     */
    private void detect_os (ref Partition part) {
        string options;
        switch (part.filesystem) {
            case FileSystem.EXT2:
            case FileSystem.EXT3:
            case FileSystem.EXT4:
                options = "ro,nosuid,nodev,noexec,noload";
                break;
            case FileSystem.XFS:
                options = "ro,nosuid,nodev,noexec,norecovery";
                break;
            case FileSystem.BTRFS:
            case FileSystem.F2FS:
            case FileSystem.NTFS:
                options = "ro,nosuid,nodev,noexec";
                break;
            default:
                return;
        }

        if (!is_safe_device_path (part.device_path)) {
            return;
        }

        string? dir = GLib.DirUtils.mkdtemp (GLib.Path.build_filename (GLib.Environment.get_tmp_dir (), "oculus-os-probe-XXXXXX"));
        if (dir == null) {
            return;
        }

        string ignored;
        bool mounted;
        if (part.filesystem == FileSystem.NTFS) {
            // Prefer the in-kernel driver (a module on Fedora, so it may be absent from a minimal live image);
            // fall back to ntfs-3g (FUSE), then to whatever `mount` picks on its own.
            mounted = run ({ "mount", "-t", "ntfs3", "-o", options, part.device_path, dir }, null, out ignored) == 0
                || run ({ "mount", "-t", "ntfs-3g", "-o", options, part.device_path, dir }, null, out ignored) == 0
                || run ({ "mount", "-o", options, part.device_path, dir }, null, out ignored) == 0;
        } else {
            mounted = run ({ "mount", "-o", options, part.device_path, dir }, null, out ignored) == 0;
        }

        if (mounted) {
            if (part.filesystem == FileSystem.NTFS) {
                if (GLib.FileUtils.test (GLib.Path.build_filename (dir, "Windows", "System32"), GLib.FileTest.IS_DIR)) {
                    part.os_id = "windows";
                    part.os_name = "Windows";
                }
            } else {
                read_os_release (dir, ref part);
            }

            run ({ "umount", dir }, null, out ignored);
        }

        GLib.DirUtils.remove (dir);
    }

    private void read_os_release (string mount_dir, ref Partition part) {
        foreach (unowned string subvolume in InstallerDaemon.OsRelease.BTRFS_SUBVOLUMES) {
            string root = subvolume == "" ? mount_dir : GLib.Path.build_filename (mount_dir, subvolume);

            foreach (unowned string file in InstallerDaemon.OsRelease.RELEASE_FILES) {
                if (apply_os_release (GLib.Path.build_filename (root, file), mount_dir, ref part)) {
                    return;
                }
            }

            // ostree/bootc deployment: <root>/ostree/deploy/<stateroot>/deploy/<checksum>.<n>/
            string deploy_base = GLib.Path.build_filename (root, InstallerDaemon.OsRelease.OSTREE_DEPLOY_DIR);
            try {
                var stateroots = GLib.Dir.open (deploy_base);
                unowned string? stateroot;
                while ((stateroot = stateroots.read_name ()) != null) {
                    string deployments = GLib.Path.build_filename (deploy_base, stateroot, "deploy");
                    var deployment_dir = GLib.Dir.open (deployments);
                    unowned string? deployment;
                    while ((deployment = deployment_dir.read_name ()) != null) {
                        foreach (unowned string file in InstallerDaemon.OsRelease.RELEASE_FILES) {
                            if (apply_os_release (GLib.Path.build_filename (deployments, deployment, file), mount_dir, ref part)) {
                                return;
                            }
                        }
                    }
                }
            } catch (GLib.FileError e) {
                // no ostree layout here
            }
        }
    }

    /**
     * Reads one candidate file. The probed filesystem is untrusted, so the path is resolved with realpath and
     * must stay inside the probe mount (an absolute symlink such as /etc/os-release -> /usr/lib/os-release would
     * resolve on the *host* and is refused); only a small regular file with a valid ID counts.
     */
    private bool apply_os_release (string path, string mount_dir, ref Partition part) {
        string? base_dir = Posix.realpath (mount_dir);
        string? real = Posix.realpath (path);
        if (base_dir == null || real == null || !real.has_prefix (base_dir + "/")) {
            return false;
        }

        try {
            var file_info = GLib.File.new_for_path (real).query_info ("standard::type,standard::size", GLib.FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
            if (file_info.get_file_type () != GLib.FileType.REGULAR || file_info.get_size () > 65536) {
                return false;
            }

            string contents;
            GLib.FileUtils.get_contents (real, out contents);

            string id, pretty_name, id_like;
            InstallerDaemon.OsRelease.parse (contents, out id, out pretty_name, out id_like);
            if (!InstallerDaemon.OsRelease.is_valid_id (id)) {
                return false;
            }

            part.os_id = id;
            part.os_name = pretty_name.length > 128 ? pretty_name.substring (0, 128) : pretty_name;
            part.os_id_like = id_like.length > 128 ? id_like.substring (0, 128) : id_like;
            return true;
        } catch (GLib.Error e) {
            return false;
        }
    }

    public int decrypt_partition (string path, string pv, string password, GLib.BusName sender) throws GLib.Error {
        check_authorized (sender);

        if (!is_safe_device_path (path) || !is_safe_name (pv)) {
            return 6;
        }

        if (password == "") {
            return 3;
        }

        if (!GLib.FileUtils.test (path, GLib.FileTest.EXISTS)) {
            return 6;
        }

        string output;
        int status = run ({ "cryptsetup", "open", "--type", "luks", "--key-file=-", path, pv }, password, out output);
        if (status != 0) {
            debug ("cryptsetup open failed: %s", output);
            return 4;
        }

        opened_mappers += pv;
        return 0;
    }

    public Disk get_logical_device (string pv) throws GLib.Error {
        if (!is_safe_name (pv)) {
            throw new GLib.IOError.INVALID_ARGUMENT ("Invalid device name");
        }

        string output;
        run_checked ({ "lsblk", "--json", "--bytes", "--output", Lsblk.COLUMNS, "/dev/mapper/" + pv }, null, out output);

        var parser = new Json.Parser ();
        parser.load_from_data (output);
        var devices = parser.get_root ().get_object ().get_array_member ("blockdevices");
        if (devices.get_length () == 0) {
            throw new GLib.IOError.NOT_FOUND ("Couldn't find a decrypted device with that name");
        }

        // The decrypted LUKS container holds the filesystem directly: present it as a one partition device.
        var device = devices.get_object_element (0);
        uint64 sector_size = device.has_member ("log-sec") ? (uint64) device.get_int_member ("log-sec") : 512;
        uint64 size = (uint64) device.get_int_member ("size");
        string fstype = device.has_member ("fstype") && !device.get_null_member ("fstype") ?
            device.get_string_member ("fstype") : "";

        Partition[] partitions = {
            Partition () {
                device_path = "/dev/mapper/" + pv,
                filesystem = Lsblk.to_filesystem (fstype),
                start_sector = 0,
                end_sector = size / sector_size - 1,
                sectors_used = PartitionUsage (),
                current_lvm_volume_group = pv
            }
        };

        return Disk () {
            name = pv,
            device_path = "/dev/mapper/" + pv,
            sectors = size / sector_size,
            sector_size = sector_size,
            partitions = partitions
        };
    }

    public void install_with_default_disk_layout (InstallConfig config, string disk, bool encrypt, string encryption_password, GLib.BusName sender) throws GLib.Error {
        check_authorized (sender);
        check_can_install ();
        validate_disk (disk);

        if (encrypt && encryption_password == "") {
            throw new GLib.IOError.INVALID_ARGUMENT ("An encryption password is required");
        }

        start_install (() => {
            LuksSpec[] luks = {};
            prepare_default_layout (disk, encrypt ? encryption_password : null, out luks);
            deploy (config, luks);
        });
    }

    public void install_with_custom_disk_layout (InstallConfig config, Mount[] disk_config, LuksCredentials[] credentials, GLib.BusName sender) throws GLib.Error {
        check_authorized (sender);
        check_can_install ();
        validate_custom_layout (disk_config);

        start_install (() => {
            LuksSpec[] luks = {};
            prepare_custom_layout (disk_config, credentials, out luks);
            deploy (config, luks);
        });
    }

    /* A locale without a charset (en_US) is ISO-8859-1 for glibc, which garbles the UTF-8 output of
     * every program (flatpak, apt-style progress bars, ...), so always ask for the UTF-8 variant. */
    private static string with_utf8_charset (string locale) {
        if (locale.contains (".")) {
            return locale;
        }

        int modifier = locale.index_of_char ('@');
        if (modifier >= 0) {
            return locale.substring (0, modifier) + ".UTF-8" + locale.substring (modifier);
        }

        return locale + ".UTF-8";
    }

    public void set_demo_mode_locale (string locale) throws GLib.Error {
        if (!Regex.match_simple ("^[A-Za-z0-9_.@-]+$", locale)) {
            throw new GLib.IOError.INVALID_ARGUMENT ("Invalid locale");
        }

        GLib.FileUtils.set_contents ("/etc/locale.conf", "LANG=%s\n".printf (with_utf8_charset (locale)));
    }

    public void trigger_demo_mode () throws GLib.Error {
        GLib.DirUtils.create_with_parents (GLib.Path.get_dirname (DEMO_MODE_FILE), 0755);
        GLib.FileUtils.set_contents (DEMO_MODE_FILE, "1\n");
    }

    // ------------------------------------------------------------------ validation

    private struct LuksSpec {
        string uuid;
        string name;
    }

    private delegate void InstallFunc () throws GLib.Error;

    /**
     * Asks polkit whether the caller may install. The Live ISO ships a rule granting this to the live
     * user; everywhere else the action requires administrator authentication, so the backend can not be
     * driven by an arbitrary local user.
     */
    private void check_authorized (string sender) throws GLib.Error {
        var bus = GLib.Bus.get_sync (GLib.BusType.SYSTEM);

        var subject_details = new GLib.VariantBuilder (new GLib.VariantType ("a{sv}"));
        subject_details.add ("{sv}", "name", new GLib.Variant.string (sender));
        var details = new GLib.VariantBuilder (new GLib.VariantType ("a{ss}"));

        var parameters = new GLib.Variant ("((sa{sv})sa{ss}us)", "system-bus-name", subject_details, POLKIT_ACTION, details, 0u, "");
        var reply = bus.call_sync (
            "org.freedesktop.PolicyKit1", "/org/freedesktop/PolicyKit1/Authority",
            "org.freedesktop.PolicyKit1.Authority", "CheckAuthorization",
            parameters, new GLib.VariantType ("((bba{ss}))"), GLib.DBusCallFlags.NONE, -1
        );

        if (!reply.get_child_value (0).get_child_value (0).get_boolean ()) {
            throw new GLib.IOError.PERMISSION_DENIED ("Not authorized to install Oculus Desktop");
        }
    }

    private void check_can_install () throws GLib.Error {
        if (installing) {
            throw new GLib.IOError.BUSY ("An installation is already running");
        }

        if (bootloader_detect () != InstallerDaemon.PartitionTable.GPT) {
            throw new GLib.IOError.NOT_SUPPORTED ("Oculus Desktop requires UEFI firmware");
        }

        string ignored;
        if (run ({ "curl", "--silent", "--output", "/dev/null", "--max-time", "10", "https://ghcr.io/v2/" }, null, out ignored) != 0) {
            throw new GLib.IOError.HOST_UNREACHABLE ("Oculus Desktop is downloaded while it installs, but there is no internet connection. Connect to a network and try again.");
        }
    }

    /** The image the installed system tracks: the release stream this installer was built for (see IMGREF_FILE). */
    private string target_imgref () {
        try {
            string contents;
            GLib.FileUtils.get_contents (IMGREF_FILE, out contents);
            string imgref = contents.strip ();
            if (Regex.match_simple ("^[a-z0-9./_-]+(:[A-Za-z0-9._-]+)?(@sha256:[0-9a-f]+)?$", imgref)) {
                return imgref;
            }
        } catch (GLib.Error e) {
            // No stream file: use the default
        }

        return Config.TARGET_IMGREF;
    }

    private static bool is_safe_device_path (string path) {
        return Regex.match_simple ("^/dev/[A-Za-z0-9/_.-]+$", path) && !path.contains ("..");
    }

    private static bool is_safe_name (string name) {
        return Regex.match_simple ("^[A-Za-z0-9_.-]{1,32}$", name);
    }

    private void validate_disk (string disk) throws GLib.Error {
        if (!is_safe_device_path (disk)) {
            throw new GLib.IOError.INVALID_ARGUMENT ("Invalid disk path");
        }

        foreach (unowned Disk candidate in get_disks (false).physical_disks) {
            if (candidate.device_path == disk) {
                return;
            }
        }

        throw new GLib.IOError.INVALID_ARGUMENT ("%s is not a disk that can be installed to", disk);
    }

    private void validate_custom_layout (Mount[] mounts) throws GLib.Error {
        bool has_root = false;
        bool has_efi = false;
        bool has_boot = false;
        bool root_on_luks = false;

        foreach (unowned Mount m in mounts) {
            if (!is_safe_device_path (m.partition_path)) {
                throw new GLib.IOError.INVALID_ARGUMENT ("Invalid partition path");
            }

            switch (m.mount_point) {
                case "/":
                    has_root = true;
                    root_on_luks = m.partition_path.has_prefix ("/dev/mapper/");
                    if (m.filesystem != FileSystem.BTRFS && m.filesystem != FileSystem.XFS && m.filesystem != FileSystem.EXT4) {
                        throw new GLib.IOError.INVALID_ARGUMENT ("The root partition must be btrfs, xfs or ext4");
                    }

                    break;
                case "/boot":
                    has_boot = true;
                    break;
                case "/boot/efi":
                    has_efi = true;
                    if (m.filesystem != FileSystem.FAT32 && m.filesystem != FileSystem.FAT16) {
                        throw new GLib.IOError.INVALID_ARGUMENT ("The EFI System Partition must be FAT32");
                    }

                    break;
                default:
                    if (m.filesystem == FileSystem.SWAP) {
                        // Swap is not part of the image layout; ignored.
                        break;
                    }

                    throw new GLib.IOError.INVALID_ARGUMENT (
                        "Unsupported mount point %s: only /, /boot and /boot/efi are supported", m.mount_point
                    );
            }
        }

        if (!has_root || !has_efi) {
            throw new GLib.IOError.INVALID_ARGUMENT ("A root partition and an EFI System Partition are required");
        }

        string scratch = "";
        foreach (unowned Mount m in mounts) {
            if (m.filesystem == FileSystem.SWAP) {
                scratch = m.partition_path;
                break;
            }
        }

        if (scratch == "" || device_size_mib (scratch) < CUSTOM_SCRATCH_MIN_MIB) {
            throw new GLib.IOError.INVALID_ARGUMENT (
                "A swap partition of at least %s GiB is required: the system image is downloaded to it during the installation"
                    .printf ((CUSTOM_SCRATCH_MIN_MIB / 1024).to_string ())
            );
        }

        if (root_on_luks && !has_boot) {
            throw new GLib.IOError.INVALID_ARGUMENT ("An encrypted root requires an unencrypted /boot partition");
        }
    }

    // ------------------------------------------------------------------ install orchestration

    private void start_install (owned InstallFunc func) {
        installing = true;

        new Thread<void*> ("oculus-install", () => {
            Step step = Step.PARTITION;
            try {
                func ();
                emit_status (Step.BOOTLOADER, 100);
            } catch (GLib.Error e) {
                emit_log (LogLevel.ERROR, e.message);
                cleanup ();
                Idle.add (() => {
                    installing = false;
                    on_error (InstallerDaemon.Error () { step = step, err = 1 });
                    return GLib.Source.REMOVE;
                });
                return null;
            }

            Idle.add (() => {
                installing = false;
                return GLib.Source.REMOVE;
            });
            return null;
        });
    }

    private void prepare_default_layout (string disk, string? password, out LuksSpec[] luks) throws GLib.Error {
        LuksSpec[] specs = {};
        luks = {};
        layout_root_device = null;
        emit_status (Step.PARTITION, 0);
        emit_log (LogLevel.INFO, "Erasing %s".printf (disk));

        // Release anything that still uses the disk
        string children;
        run ({ "lsblk", "--noheadings", "--raw", "--paths", "--output", "PATH", disk }, null, out children);
        foreach (unowned string path in children.strip ().split ("\n")) {
            if (path != disk && path != "") {
                string ignored;
                run ({ "umount", "--recursive", path }, null, out ignored);
                run ({ "swapoff", path }, null, out ignored);
            }
        }

        run_checked ({ "wipefs", "--all", "--force", disk });
        run_checked ({ "sgdisk", "--zap-all", disk });
        run_checked ({
            "sgdisk",
            "--new=1:0:+%lluM".printf (EFI_MIB), "--typecode=1:EF00", "--change-name=1:EFI System Partition",
            "--new=2:0:+%lluM".printf (BOOT_MIB), "--typecode=2:8300", "--change-name=2:boot",
            "--new=3:0:-%lluM".printf (SCRATCH_MIB), password != null ? "--typecode=3:8309" : "--typecode=3:8300", "--change-name=3:root",
            // Last partition: scratch space while the image is downloaded and deployed (the live system's RAM is
            // too small for that). It is removed and merged into root once the install has succeeded.
            "--new=4:0:0", "--typecode=4:8300", "--change-name=4:scratch",
            disk
        });

        string ignored;
        run ({ "partprobe", disk }, null, out ignored);
        run ({ "udevadm", "settle" }, null, out ignored);
        emit_status (Step.PARTITION, 30);

        string efi = partition_path (disk, 1);
        string boot = partition_path (disk, 2);
        string root = partition_path (disk, 3);

        scratch_part = partition_path (disk, 4);
        layout_disk = disk;
        layout_root_part = root;

        // A previous install (older installers made this partition swap) leaves a swap signature on partition 4
        // (mkfs.ext4 doesn't clear it), and systemd may have activated it. Release and wipe every new partition before formatting.
        run ({ "swapoff", scratch_part }, null, out ignored);
        foreach (unowned string part in new string[] { efi, boot, root, scratch_part }) {
            run_checked ({ "wipefs", "--all", "--force", part });
        }

        run_checked ({ "mkfs.fat", "-F", "32", "-n", "EFI", efi });
        run_checked ({ "mkfs.ext4", "-F", "-L", "boot", boot });
        setup_scratch (scratch_part);
        emit_status (Step.PARTITION, 50);

        string root_device = root;
        if (password != null) {
            emit_log (LogLevel.INFO, "Creating LUKS2 container on %s".printf (root));
            layout_password = password;
            run_checked ({ "cryptsetup", "luksFormat", "--type", "luks2", "--batch-mode", "--key-file=-", root }, password);
            run_checked ({ "cryptsetup", "open", "--type", "luks2", "--key-file=-", root, ROOT_MAPPER }, password);
            opened_mappers += ROOT_MAPPER;
            root_device = "/dev/mapper/" + ROOT_MAPPER;
            layout_root_device = root_device;

            string uuid;
            run_checked ({ "cryptsetup", "luksUUID", root }, null, out uuid);
            specs += LuksSpec () { uuid = uuid.strip (), name = ROOT_MAPPER };
        }

        run_checked ({ "mkfs.btrfs", "--force", "--label", "oculus-root", root_device });
        emit_status (Step.PARTITION, 80);

        mount_sysroot (root_device, boot, efi);
        luks = specs;
        emit_status (Step.PARTITION, 100);
    }

    /** Formats and mounts the scratch partition and points the live system's temporary directory at it. */
    private void setup_scratch (string device) throws GLib.Error {
        // Copy first: callers pass the scratch_part field itself, and assigning it releases the string `device` points to
        string part = device.dup ();
        scratch_part = part;
        run_checked ({ "mkfs.ext4", "-F", "-m", "0", "-L", "scratch", part });
        GLib.DirUtils.create_with_parents (SCRATCH_DIR, 0755);
        run_checked ({ "mount", "-t", "ext4", part, SCRATCH_DIR });
        // bootc (through the skopeo proxy it starts in the host mount namespace) unpacks layers into the live
        // system's /var/tmp, which is RAM backed and far too small; point it at the scratch partition.
        run_checked ({ "mount", "--bind", SCRATCH_DIR, "/var/tmp" });
    }

    private static uint64 device_size_mib (string path) {
        try {
            var process = new GLib.Subprocess (GLib.SubprocessFlags.STDOUT_PIPE, "blockdev", "--getsize64", path);
            string output;
            process.communicate_utf8 (null, null, out output, null);
            return uint64.parse (output.strip ()) / (1024 * 1024);
        } catch (GLib.Error e) {
            return 0;
        }
    }

    private void prepare_custom_layout (Mount[] mounts, LuksCredentials[] credentials, out LuksSpec[] luks) throws GLib.Error {
        LuksSpec[] specs = {};
        luks = {};
        emit_status (Step.PARTITION, 0);

        string root = "";
        string boot = "";
        string efi = "";
        string scratch = "";

        foreach (unowned Mount m in mounts) {
            if (m.filesystem == FileSystem.SWAP) {
                if (scratch == "") {
                    scratch = m.partition_path;
                }

                continue;
            }

            if (m.should_format ()) {
                emit_log (LogLevel.INFO, "Formatting %s as %s".printf (m.partition_path, m.filesystem.to_string ()));
                format (m.partition_path, m.filesystem, m.mount_point);
            }

            switch (m.mount_point) {
                case "/": root = m.partition_path; break;
                case "/boot": boot = m.partition_path; break;
                case "/boot/efi": efi = m.partition_path; break;
            }
        }

        if (root.has_prefix ("/dev/mapper/")) {
            string name = GLib.Path.get_basename (root);
            foreach (unowned LuksCredentials cred in credentials) {
                if (cred.pv == name) {
                    string uuid;
                    run_checked ({ "cryptsetup", "luksUUID", cred.device }, null, out uuid);
                    specs += LuksSpec () { uuid = uuid.strip (), name = name };
                }
            }

            if (specs.length == 0) {
                throw new GLib.IOError.INVALID_ARGUMENT ("The encrypted root partition was not unlocked");
            }
        }

        // The swap partition doubles as scratch space while the image is downloaded, and becomes swap again
        // afterwards (cleanup). validate_custom_layout made sure it exists and is large enough.
        string ignored;
        run ({ "swapoff", scratch }, null, out ignored);
        run_checked ({ "wipefs", "--all", "--force", scratch });
        setup_scratch (scratch);

        emit_status (Step.PARTITION, 50);
        mount_sysroot (root, boot, efi);
        luks = specs;
        emit_status (Step.PARTITION, 100);
    }

    private void format (string path, FileSystem fs, string mount_point) throws GLib.Error {
        string label = mount_point == "/" ? "oculus-root" : (mount_point == "/boot" ? "boot" : "EFI");
        run_checked ({ "wipefs", "--all", "--force", path });
        switch (fs) {
            case FileSystem.BTRFS:
                run_checked ({ "mkfs.btrfs", "--force", "--label", label, path });
                break;
            case FileSystem.XFS:
                run_checked ({ "mkfs.xfs", "-f", "-L", label, path });
                break;
            case FileSystem.EXT4:
                run_checked ({ "mkfs.ext4", "-F", "-L", label, path });
                break;
            case FileSystem.FAT16:
            case FileSystem.FAT32:
                run_checked ({ "mkfs.fat", "-F", "32", "-n", label, path });
                break;
            default:
                throw new GLib.IOError.NOT_SUPPORTED ("Cannot format %s as %s", path, fs.to_string ());
        }
    }

    private void mount_sysroot (string root, string boot, string efi) throws GLib.Error {
        GLib.DirUtils.create_with_parents (SYSROOT, 0755);
        string ignored;
        run ({ "umount", "--recursive", SYSROOT }, null, out ignored);

        run_checked ({ "mount", root, SYSROOT });

        if (boot != "") {
            GLib.DirUtils.create_with_parents (SYSROOT + "/boot", 0755);
            run_checked ({ "mount", boot, SYSROOT + "/boot" });
        }

        GLib.DirUtils.create_with_parents (SYSROOT + "/boot/efi", 0755);
        run_checked ({ "mount", efi, SYSROOT + "/boot/efi" });
    }

    private static string partition_path (string disk, int number) {
        unichar last = disk.get_char (disk.length - 1);
        return last.isdigit () ? "%sp%d".printf (disk, number) : "%s%d".printf (disk, number);
    }

    // ------------------------------------------------------------------ deployment

    private void deploy (InstallConfig config, LuksSpec[] luks) throws GLib.Error {
        emit_status (Step.EXTRACT, 0);

        string root_uuid;
        run_checked ({ "findmnt", "--noheadings", "--output", "UUID", "--target", SYSROOT }, null, out root_uuid);

        string imgref = target_imgref ();
        string[] bootc_args = {
            "bootc", "install", "to-filesystem",
            "--source-imgref", "containers-storage:" + imgref,
            "--target-imgref", imgref,
            // The image was just pulled; nothing to re-check against the registry
            "--skip-fetch-check",
            "--karg", "rhgb", "--karg", "quiet",
            "--root-mount-spec", "UUID=" + root_uuid.strip ()
        };

        string boot_uuid;
        if (run ({ "findmnt", "--noheadings", "--output", "UUID", SYSROOT + "/boot" }, null, out boot_uuid) == 0
            && boot_uuid.strip () != "") {
            bootc_args += "--boot-mount-spec";
            bootc_args += "UUID=" + boot_uuid.strip ();
        }

        foreach (unowned LuksSpec spec in luks) {
            bootc_args += "--karg";
            bootc_args += "rd.luks.name=%s=%s".printf (spec.uuid, spec.name);
        }

        bootc_args += "/target";

        pull_image (imgref);

        string[] podman = { "podman", "run" };
        podman += "--rm";
        podman += "--privileged";
        podman += "--pid=host";
        podman += "--security-opt=label=type:unconfined_t";
        podman += "--pull=never";
        podman += "-v";
        podman += "/dev:/dev";
        podman += "-v";
        podman += "/var/lib/containers:/var/lib/containers";
        podman += "-v";
        podman += SYSROOT + ":/target";

        podman += imgref;
        foreach (unowned string arg in bootc_args) {
            podman += arg;
        }

        emit_log (LogLevel.INFO, "Deploying %s".printf (imgref));
        stream (podman, Step.EXTRACT, 45, 100);

        emit_status (Step.CONFIGURE, 0);
        configure_system (config);
        emit_status (Step.CONFIGURE, 100);

        emit_status (Step.BOOTLOADER, 0);
        cleanup (true);
        emit_status (Step.BOOTLOADER, 90);
    }

    /** Downloads the image into the container storage on the scratch partition. */
    private void pull_image (string imgref) throws GLib.Error {
        if (scratch_part == null) {
            throw new GLib.IOError.FAILED ("No scratch space for the download");
        }

        check_scratch_space ();

        string storage = SCRATCH_DIR + "/containers";
        GLib.DirUtils.create_with_parents (storage, 0755);
        GLib.DirUtils.create_with_parents ("/var/lib/containers", 0755);
        run_checked ({ "mount", "--bind", storage, "/var/lib/containers" });
        containers_mounted = true;

        emit_log (LogLevel.INFO, "Downloading %s".printf (imgref));
        try {
            stream ({ "podman", "pull", imgref }, Step.EXTRACT, 0, 45);
        } catch (GLib.Error e) {
            // The raw c/storage error ("exhausting input failed ... no space left on device") says nothing about
            // which disk is full or what to do about it.
            string free;
            if (run ({ "df", "--block-size=1M", "--output=avail", SCRATCH_DIR }, null, out free) == 0) {
                emit_log (LogLevel.ERROR, "Scratch space left after the failed download: %s MiB".printf (free.replace ("Avail", "").strip ()));
            }

            throw e;
        }
    }

    private bool containers_mounted = false;

    /** Fails with a readable message instead of a c/storage "no space left on device" halfway through the pull. */
    private void check_scratch_space () throws GLib.Error {
        var info = GLib.File.new_for_path (SCRATCH_DIR).query_filesystem_info (GLib.FileAttribute.FILESYSTEM_FREE);
        uint64 free_mib = info.get_attribute_uint64 (GLib.FileAttribute.FILESYSTEM_FREE) / (1024 * 1024);
        if (free_mib < PULL_PEAK_MIB) {
            throw new GLib.IOError.FAILED (
                "Not enough scratch space to download the system image: %s MiB free, %s MiB needed".printf (free_mib.to_string (), PULL_PEAK_MIB.to_string ())
            );
        }
    }

    private void configure_system (InstallConfig config) throws GLib.Error {
        // bootc finalizes the deployment by leaving the target filesystem read-only
        string ignored;
        run ({ "mount", "-o", "remount,rw", SYSROOT }, null, out ignored);
        string? deployment = find_deployment ();
        if (deployment == null) {
            emit_log (LogLevel.WARN, "Could not locate the deployment to configure; first boot settings will be used");
            return;
        }

        string etc = deployment + "/etc";
        emit_log (LogLevel.INFO, "Configuring %s".printf (etc));

        if (Regex.match_simple ("^[A-Za-z0-9_.@-]+$", config.lang)) {
            GLib.FileUtils.set_contents (etc + "/locale.conf", "LANG=%s\n".printf (with_utf8_charset (config.lang)));
            label_file (etc + "/locale.conf", "locale_t");
        }

        if (Regex.match_simple ("^[a-z0-9_-]+$", config.keyboard_layout)) {
            string vconsole = "KEYMAP=%s\nXKBLAYOUT=%s\n".printf (config.keyboard_layout, config.keyboard_layout);
            if (Regex.match_simple ("^[A-Za-z0-9_-]+$", config.keyboard_variant)) {
                vconsole += "XKBVARIANT=%s\n".printf (config.keyboard_variant);
            }

            GLib.FileUtils.set_contents (etc + "/vconsole.conf", vconsole);
            label_file (etc + "/vconsole.conf", "etc_t");
        }

        if (Regex.match_simple ("^[A-Za-z0-9-]{1,63}$", config.hostname)) {
            GLib.FileUtils.set_contents (etc + "/hostname", config.hostname + "\n");
            label_file (etc + "/hostname", "hostname_etc_t");
        }
    }

    /**
     * The live system runs with SELinux disabled, so files written here carry no label and the enforcing
     * installed system (hostnamed, localed) could not update them later. Label them explicitly.
     */
    private void label_file (string path, string type) {
        string ignored;
        run ({ "setfattr", "-n", "security.selinux", "-v", "system_u:object_r:%s:s0".printf (type), path }, null, out ignored);
    }

    private string? find_deployment () {
        try {
            var deploy_root = GLib.File.new_for_path (SYSROOT + "/ostree/deploy");
            var stateroots = deploy_root.enumerate_children (GLib.FileAttribute.STANDARD_NAME, 0);
            GLib.FileInfo stateroot;
            while ((stateroot = stateroots.next_file ()) != null) {
                var deployments = deploy_root.get_child (stateroot.get_name ()).get_child ("deploy");
                var iter = deployments.enumerate_children (GLib.FileAttribute.STANDARD_NAME, 0);
                GLib.FileInfo info;
                while ((info = iter.next_file ()) != null) {
                    if (info.get_name ().has_suffix (".0")) {
                        return deployments.get_child (info.get_name ()).get_path ();
                    }
                }
            }
        } catch (GLib.Error e) {
            warning ("Unable to find deployment: %s", e.message);
        }

        return null;
    }

    private void cleanup (bool installed = false) {
        string ignored;
        run ({ "sync" }, null, out ignored);

        // The scratch partition is only needed while installing. Release it, then give its space to root (the
        // target filesystem must still be mounted for the online resize).
        bool reclaimed = false;
        if (scratch_part != null) {
            if (containers_mounted) {
                run ({ "umount", "/var/lib/containers" }, null, out ignored);
                containers_mounted = false;
            }

            run ({ "umount", "/var/tmp" }, null, out ignored);
            run ({ "umount", SCRATCH_DIR }, null, out ignored);

            if (installed) {
                reclaimed = reclaim_scratch ();
            }

            if (!reclaimed && !table_rewritten) {
                // Nothing was changed: keep the space as swap
                run ({ "mkswap", "--force", "--label", "swap", scratch_part }, null, out ignored);
            } else if (!reclaimed) {
                // The partition table already gives this space to root; writing a swap signature there would corrupt
                // the filesystem once it grows into it. Leave it alone.
                emit_log (LogLevel.WARN, "The scratch space could not be merged into the root partition; the partition was enlarged, grow the encrypted container (if any) and the filesystem after the first boot");
            }
        }

        run ({ "umount", "--recursive", SYSROOT }, null, out ignored);
        if (containers_mounted) {
            run ({ "umount", "/var/lib/containers" }, null, out ignored);
            containers_mounted = false;
        }

        scratch_part = null;
        table_rewritten = false;
        layout_password = null;
        layout_disk = null;
        layout_root_part = null;
        layout_root_device = null;

        foreach (unowned string mapper in opened_mappers) {
            run ({ "cryptsetup", "close", mapper }, null, out ignored);
        }

        opened_mappers = {};
    }

    /**
     * Deletes the scratch partition (the last one) and grows the root partition, the LUKS container and the
     * btrfs filesystem into the space it occupied. Returns false, with nothing changed, if that is not possible.
     */
    private bool reclaim_scratch () {
        if (layout_disk == null || layout_root_part == null) {
            return false;
        }

        string disk = layout_disk;

        try {
            string info;
            run_checked ({ "sgdisk", "--info=3", disk }, null, out info);

            string? first_sector = null;
            string? type_code = null;
            string? part_guid = null;
            foreach (unowned string line in info.split ("\n")) {
                if (line.has_prefix ("First sector:")) {
                    first_sector = line.split (" ")[2];
                } else if (line.has_prefix ("Partition GUID code:")) {
                    type_code = line.split (" ")[3];
                } else if (line.has_prefix ("Partition unique GUID:")) {
                    part_guid = line.split (":")[1].strip ();
                }
            }

            if (first_sector == null || type_code == null || part_guid == null
                || !Regex.match_simple ("^[0-9]+$", first_sector)
                || !Regex.match_simple ("^[0-9A-Fa-f-]+$", type_code)
                || !Regex.match_simple ("^[0-9A-Fa-f-]+$", part_guid)) {
                emit_log (LogLevel.WARN, "Could not read the root partition geometry; keeping the scratch partition as swap");
                return false;
            }

            emit_log (LogLevel.INFO, "Growing the root partition into the scratch space");

            // One sgdisk invocation writes one table: root keeps its start sector, type, name and unique GUID
            run_checked ({
                "sgdisk",
                "--delete=4", "--delete=3",
                "--new=3:%s:0".printf (first_sector),
                "--typecode=3:%s".printf (type_code),
                "--partition-guid=3:%s".printf (part_guid),
                "--change-name=3:root",
                disk
            });

            table_rewritten = true;

            // The kernel still lists partition 4, which overlaps the grown partition 3 and makes it refuse the
            // resize. Drop it first, then resize the (mounted or LUKS-mapped) root partition in place.
            string ignored;
            run ({ "partx", "--delete", "--nr", "4", disk }, null, out ignored);
            run_checked ({ "partx", "--update", "--nr", "3", disk });
            run ({ "udevadm", "settle" }, null, out ignored);

            if (layout_root_device != null) {
                // Resizing an unlocked LUKS2 container needs the passphrase again
                run_checked ({ "cryptsetup", "resize", "--key-file=-", GLib.Path.get_basename (layout_root_device) }, layout_password);
            }

            run_checked ({ "mount", "-o", "remount,rw", SYSROOT });
            run_checked ({ "btrfs", "filesystem", "resize", "max", SYSROOT });
            return true;
        } catch (GLib.Error e) {
            emit_log (LogLevel.WARN, "Could not reclaim the scratch space: %s".printf (e.message));
            return false;
        }
    }

    // ------------------------------------------------------------------ process helpers

    private void emit_log (LogLevel level, string message) {
        Idle.add (() => {
            on_log_message (level, message);
            return GLib.Source.REMOVE;
        });
    }

    private void emit_status (Step step, int percent) {
        Idle.add (() => {
            on_status (InstallerDaemon.Status () { step = step, percent = percent });
            return GLib.Source.REMOVE;
        });
    }

    /** Runs a command and captures its output; returns the exit status, or -1 if it could not be run. */
    private int run (string[] argv, string? input, out string output) {
        var flags = GLib.SubprocessFlags.STDOUT_PIPE | GLib.SubprocessFlags.STDERR_MERGE;
        if (input != null) {
            flags |= GLib.SubprocessFlags.STDIN_PIPE;
        }

        try {
            var process = new GLib.Subprocess.newv (argv, flags);
            process.communicate_utf8 (input, null, out output, null);
            return process.get_if_exited () ? process.get_exit_status () : -1;
        } catch (GLib.Error e) {
            output = e.message;
            return -1;
        }
    }

    private void run_checked (string[] argv, string? input = null, out string output = null) throws GLib.Error {
        string result;
        int status = run (argv, input, out result);
        output = result;
        if (status != 0) {
            // Never log the input: it may be a passphrase.
            throw new GLib.IOError.FAILED ("%s failed (%d): %s".printf (argv[0], status, result.strip ()));
        }
    }

    private void stream (string[] argv, Step step, int low = 0, int high = 100) throws GLib.Error {
        var process = new GLib.Subprocess.newv (argv, GLib.SubprocessFlags.STDOUT_PIPE | GLib.SubprocessFlags.STDERR_MERGE);
        var reader = new GLib.DataInputStream (process.get_stdout_pipe ());

        int percent = 5;
        string? line;
        while ((line = reader.read_line_utf8 ()) != null) {
            string text = line.strip ();
            if (text == "") {
                continue;
            }

            emit_log (LogLevel.INFO, text);

            // bootc has no machine readable progress here, so derive a smooth estimate from its output.
            if (text.contains ("Installing bootloader") || text.contains ("bootupd")) {
                percent = int.max (percent, 92);
            } else if (text.contains ("Deploying container image") || text.contains ("Deploying")) {
                percent = int.max (percent, 40);
            } else if (text.contains ("Importing") || text.contains ("Fetching") || text.contains ("layers")) {
                percent = int.max (percent, 15);
            } else {
                percent = int.min (90, percent + 1);
            }

            emit_status (step, low + percent * (high - low) / 100);
        }

        process.wait ();
        if (!process.get_successful ()) {
            throw new GLib.IOError.FAILED ("%s exited with status %d".printf (argv[0], process.get_exit_status ()));
        }

        emit_status (step, high);
    }
}
