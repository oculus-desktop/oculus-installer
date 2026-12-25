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
[CCode (cname = "ioctl", cheader_filename = "sys/ioctl.h")]
private extern int ioctl (int descriptor, ulong request, void* argument);

[DBus (name = "com.oculusdesktop.InstallerDaemon")]
public class InstallerDaemon.BootcBackend : GLib.Object {
    public signal void on_log_message (InstallerDaemon.LogLevel level, string message);
    public signal void on_status (InstallerDaemon.Status status);
    public signal void on_error (InstallerDaemon.Error error);

    private const string POLKIT_ACTION = "com.oculusdesktop.installer.install";
    // The paths are variables so that tests can put a directory of their own in place of the machine
    internal static string SYSROOT = "/mnt/sysroot";
    internal static string EFI_FIRMWARE_DIR = "/sys/firmware/efi";
    internal static string CONTAINERS_DIR = "/var/lib/containers";
    internal static string LOCALE_CONF = "/etc/locale.conf";
    internal static string KEYMAPS_DIR = "/usr/lib/kbd/keymaps/xkb";
    internal static string WORDLIST = RecoveryKey.WORDLIST;
    // The image is downloaded into a temporary directory on the new root filesystem (the live system's RAM is far
    // too small for it) and the directory is deleted once the system is deployed. Measured with os-image:latest
    // (Dec 2026): 4.2 GB compressed, 9.7 GB unpacked, 9.5 GiB deployed; the pull peaked at 13.7 GiB. Swap is zram
    // (zram-generator-defaults in the os-image), as on Fedora Workstation.
    private const string SCRATCH_NAME = "/.oculus-scratch";
    private const string ESP_TYPE_GUID = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b";
    private const string BASIC_DATA_TYPE_GUID = "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7";

    // Smallest root partition, and the free space it needs before the download starts (pull peak plus deployment)
    private const uint64 ROOT_MIN_MIB = 28672;
    internal static uint64 REQUIRED_FREE_MIB = 24576;
    internal static string SIGNATURE_POLICY = "/etc/containers/policy.json";
    internal static string IMGREF_FILE = "/usr/lib/oculus-installer/imgref";
    private const string ROOT_MAPPER = "oculus-root";
    internal static string DEMO_MODE_FILE = "/run/oculus-live/demo-mode";
    private const uint64 EFI_MIB = 512;
    private const uint64 BOOT_MIB = 1024;
    internal static string SECURE_BOOT_VAR = "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c";
    internal static string KEY_DIR = "/run/oculus-installer";
    private const ulong IOC_OPAL_GET_STATUS = 0x800870ECUL;
    private const uint32 OPAL_FL_SUPPORTED = 0x1;
    private const uint32 OPAL_FL_LOCKING_ENABLED = 0x4;
    // Of the TPM-unlocked root of the last install, for the GUI to show once; kept in memory only
    private string recovery_key = "";

    private bool installing = false;
    private string[] opened_mappers = {};

    // ------------------------------------------------------------------ D-Bus API

    public InstallerDaemon.PartitionTable bootloader_detect () throws GLib.Error {
        if (GLib.FileUtils.test (EFI_FIRMWARE_DIR, GLib.FileTest.IS_DIR)) {
            return InstallerDaemon.PartitionTable.GPT;
        }

        return InstallerDaemon.PartitionTable.MSDOS;
    }

    public uint64 get_minimum_disk_size () throws GLib.Error {
        // ESP + /boot + a root that can hold the download and the deployed image at the same time
        uint64 mib = EFI_MIB + BOOT_MIB + ROOT_MIN_MIB;
        return mib * 1024 * 1024;
    }

    /**
     * Whether the root can be unlocked by the TPM: a TPM 2.0 that systemd can use, and Secure Boot on (the key is
     * bound to the Secure Boot state in PCR 7, which protects nothing when anything may be booted).
     */
    public bool get_tpm_unlock_available () throws GLib.Error {
        string ignored;
        return secure_boot_enabled () && run ({ "systemd-analyze", "has-tpm2", "--quiet" }, null, out ignored) == 0;
    }

    /** The recovery key of the drive that was just installed with TPM unlock. */
    public string get_recovery_key (GLib.BusName sender) throws GLib.Error {
        check_authorized (sender);
        return recovery_key;
    }

    private static bool secure_boot_enabled () {
        try {
            uint8[] contents;
            GLib.File.new_for_path (SECURE_BOOT_VAR).load_contents (null, out contents, null);
            // Four bytes of variable attributes, then the value
            return contents.length >= 5 && contents[4] == 1;
        } catch (GLib.Error e) {
            return false;
        }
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
                current_lvm_volume_group = pv,
                // Every string has to be set: D-Bus can't carry a null one, and the daemon crashed trying
                os_id = "",
                os_name = "",
                os_id_like = "",
                part_name = ""
            }
        };

        return Disk () {
            name = pv,
            device_path = "/dev/mapper/" + pv,
            sectors = size / sector_size,
            sector_size = sector_size,
            transport = "",
            partitions = partitions
        };
    }

    public void install_with_default_disk_layout (InstallConfig config, string disk, bool encrypt, string encryption_password, bool tpm_unlock, GLib.BusName sender) throws GLib.Error {
        check_authorized (sender);
        check_can_install ();
        validate_disk (disk);

        if (encrypt) {
            validate_encryption (encryption_password, tpm_unlock);
        }

        start_install (() => {
            LuksSpec[] luks = {};
            prepare_default_layout (disk, encrypt ? encryption_password : null, encrypt && tpm_unlock, out luks);
            deploy (config, luks);
        });
    }

    public void install_with_custom_disk_layout (InstallConfig config, Mount[] disk_config, LuksCredentials[] credentials, bool encrypt, string encryption_password, bool tpm_unlock, GLib.BusName sender) throws GLib.Error {
        check_authorized (sender);
        check_can_install ();
        validate_custom_layout (disk_config);
        if (encrypt) {
            validate_encryption (encryption_password, tpm_unlock);
            validate_encryptable (disk_config);
        }

        // The install thread outlives this call, which frees its array arguments: the closure needs its own copies
        Mount[] mounts = disk_config;
        LuksCredentials[] luks_credentials = credentials;

        start_install (() => {
            LuksSpec[] luks = {};
            prepare_custom_layout (mounts, luks_credentials, encrypt ? encryption_password : null, encrypt && tpm_unlock, out luks);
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

        GLib.FileUtils.set_contents (LOCALE_CONF, "LANG=%s\n".printf (with_utf8_charset (locale)));
    }

    public void trigger_demo_mode () throws GLib.Error {
        GLib.DirUtils.create_with_parents (GLib.Path.get_dirname (DEMO_MODE_FILE), 0755);
        GLib.FileUtils.set_contents (DEMO_MODE_FILE, "1\n");
    }

    // ------------------------------------------------------------------ validation

    private void validate_encryption (string password, bool tpm_unlock) throws GLib.Error {
        if (!tpm_unlock && password == "") {
            throw new GLib.IOError.INVALID_ARGUMENT ("An encryption password is required");
        }

        if (tpm_unlock && !get_tpm_unlock_available ()) {
            throw new GLib.IOError.NOT_SUPPORTED ("Unlocking with the security chip needs a TPM 2.0 and Secure Boot");
        }
    }

    /* Encrypting a chosen root replaces what is on it, and the kernel must stay readable outside it */
    private void validate_encryptable (Mount[] mounts) throws GLib.Error {
        bool has_boot = false;
        foreach (unowned Mount m in mounts) {
            if (m.mount_point == "/boot") {
                has_boot = true;
            } else if (m.mount_point == "/" && (!m.should_format () || m.partition_path.has_prefix ("/dev/mapper/"))) {
                throw new GLib.IOError.INVALID_ARGUMENT ("Only a root partition that is formatted can be encrypted");
            }
        }

        if (!has_boot) {
            throw new GLib.IOError.INVALID_ARGUMENT ("An encrypted root needs a separate /boot partition");
        }
    }

    private struct LuksSpec {
        string uuid;
        string name;
        bool tpm;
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

        foreach (unowned Mount m in mounts) {
            if (m.mount_point == "/" && device_size_mib (m.partition_path) < ROOT_MIN_MIB) {
                throw new GLib.IOError.INVALID_ARGUMENT (
                    "The root partition must be at least %s GiB".printf ((ROOT_MIN_MIB / 1024).to_string ())
                );
            }
        }

        if (root_on_luks && !has_boot) {
            throw new GLib.IOError.INVALID_ARGUMENT ("An encrypted root requires an unencrypted /boot partition");
        }
    }

    // ------------------------------------------------------------------ install orchestration

    private void start_install (owned InstallFunc func) {
        installing = true;
        recovery_key = "";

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

    private void prepare_default_layout (string disk, string? password, bool tpm_unlock, out LuksSpec[] luks) throws GLib.Error {
        LuksSpec[] specs = {};
        luks = {};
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
            "--new=3:0:0", password != null ? "--typecode=3:8309" : "--typecode=3:8300", "--change-name=3:root",
            disk
        });

        string ignored;
        run ({ "partprobe", disk }, null, out ignored);
        run ({ "udevadm", "settle" }, null, out ignored);
        emit_status (Step.PARTITION, 30);

        string efi = partition_path (disk, 1);
        string boot = partition_path (disk, 2);
        string root = partition_path (disk, 3);

        // A previous install leaves signatures behind where the new partitions start; wipe them before formatting
        foreach (unowned string part in new string[] { efi, boot, root }) {
            run_checked ({ "wipefs", "--all", "--force", part });
        }

        run_checked ({ "mkfs.fat", "-F", "32", "-n", "EFI", efi });
        run_checked ({ "mkfs.ext4", "-F", "-L", "boot", boot });
        emit_status (Step.PARTITION, 50);

        string root_device = root;
        if (password != null) {
            specs += create_root_container (root, password, tpm_unlock);
            root_device = "/dev/mapper/" + ROOT_MAPPER;
        }

        run_checked ({ "mkfs.btrfs", "--force", "--label", "oculus-root", root_device });
        emit_status (Step.PARTITION, 80);

        mount_sysroot (root_device, boot, efi);
        luks = specs;
        emit_status (Step.PARTITION, 100);
    }

    /* Encrypts a partition that will be the root, and leaves it open as ROOT_MAPPER */
    private LuksSpec create_root_container (string device, string password, bool tpm_unlock) throws GLib.Error {
        emit_log (LogLevel.INFO, "Creating LUKS2 container on %s".printf (device));
        if (tpm_unlock) {
            create_tpm_container (device);
        } else {
            if (!opal_available (device) || !format_with_passphrase_on_drive (device, password)) {
                run_checked ({ "cryptsetup", "luksFormat", "--type", "luks2", "--batch-mode", "--key-file=-", device }, password);
            }

            run_checked ({ "cryptsetup", "open", "--type", "luks2", "--key-file=-", device, ROOT_MAPPER }, password);
            opened_mappers += ROOT_MAPPER;
        }

        string uuid;
        run_checked ({ "cryptsetup", "luksUUID", device }, null, out uuid);
        return LuksSpec () { uuid = uuid.strip (), name = ROOT_MAPPER, tpm = tpm_unlock };
    }

    /* Whether the drive can encrypt by itself and nobody has taken it over yet, as Disks' opal-status asks */
    private bool opal_available (string device) {
        int descriptor = Posix.open (device, Posix.O_RDONLY | Posix.O_NONBLOCK);
        if (descriptor < 0) {
            return false;
        }

        uint32 status[2] = { 0, 0 };
        int result = ioctl (descriptor, IOC_OPAL_GET_STATUS, status);
        Posix.close (descriptor);
        return result == 0 && (status[0] & OPAL_FL_SUPPORTED) != 0 && (status[0] & OPAL_FL_LOCKING_ENABLED) == 0;
    }

    /**
     * Encrypts with the drive's own hardware, which is preferred where it works. The drive also wants an admin
     * password, needed only to reset or re-provision it: the one thing the person is sure to keep is used for that.
     * Returns false, leaving the partition to be encrypted in software, if the drive refuses.
     */
    private bool format_on_drive (string device, string key_file, string admin_password) {
        emit_log (LogLevel.INFO, "Using the drive's own encryption");
        string output;
        int status = run ({
            "cryptsetup", "luksFormat", "--type", "luks2", "--hw-opal-only", "--batch-mode", device, key_file
        }, admin_password + "\n", out output);
        if (status == 0) {
            return true;
        }

        emit_log (LogLevel.WARN, "The drive could not be set up (%d), encrypting in software instead".printf (status));
        run ({ "wipefs", "--all", "--force", device }, null, out output);
        return false;
    }

    private bool format_with_passphrase_on_drive (string device, string passphrase) throws GLib.Error {
        GLib.DirUtils.create_with_parents (KEY_DIR, 0700);
        var key_file = GLib.File.new_for_path (KEY_DIR + "/passphrase");
        key_file.replace_contents (passphrase.data, null, false, GLib.FileCreateFlags.PRIVATE, null);
        try {
            return format_on_drive (device, key_file.get_path (), passphrase);
        } finally {
            GLib.FileUtils.unlink (key_file.get_path ());
        }
    }

    /**
     * Creates and opens a LUKS2 container that only the TPM (at startup) and a recovery key can unlock. It is made
     * with a random key, which is removed again once both are enrolled.
     */
    private void create_tpm_container (string device) throws GLib.Error {
        GLib.DirUtils.create_with_parents (KEY_DIR, 0700);
        var key_file = GLib.File.new_for_path (KEY_DIR + "/setup-key");

        var key = new uint8[64];
        size_t read;
        GLib.File.new_for_path ("/dev/urandom").read ().read_all (key, out read);
        key_file.replace_contents (key, null, false, GLib.FileCreateFlags.PRIVATE, null);

        try {
            string path = key_file.get_path ();
            // Made before the volume, because a self-encrypting drive takes it as its admin password
            var words = RecoveryKey.generate (WORDLIST);
            if (!opal_available (device) || !format_on_drive (device, path, words)) {
                run_checked ({ "cryptsetup", "luksFormat", "--type", "luks2", "--batch-mode", "--key-file", path, device });
            }

            run_checked ({ "cryptsetup", "open", "--type", "luks2", "--key-file", path, device, ROOT_MAPPER });
            opened_mappers += ROOT_MAPPER;

            emit_log (LogLevel.INFO, "Creating a recovery key");
            // The key is only ever handed to cryptsetup on standard input, and never logged
            run_checked ({
                "cryptsetup", "luksAddKey", "--batch-mode", "--new-key-slot", "1", "--key-file", path, device, "-"
            }, words);
            // Marked, so that it is known to be words and no swap is offered for it
            run_checked (
                { "cryptsetup", "token", "import", device },
                "{\"type\": \"oculus-recovery\", \"keyslots\": [\"1\"]}"
            );
            recovery_key = words;

            emit_log (LogLevel.INFO, "Binding the drive to the security chip");
            run_checked ({ "systemd-cryptenroll", "--unlock-key-file=" + path, "--tpm2-device=auto", "--tpm2-pcrs=7", device });
            run_checked ({ "cryptsetup", "luksRemoveKey", "--batch-mode", device, path });
        } finally {
            GLib.FileUtils.unlink (key_file.get_path ());
        }
    }

    /**
     * The console keymap for the passphrase (or recovery key) prompt at startup, which would otherwise be US. The
     * initramfs is the generic one from the image, so it only learns the layout from the kernel command line.
     */
    private static string? console_keymap (InstallConfig config) {
        if (!Regex.match_simple ("^[a-z0-9_-]+$", config.keyboard_layout)) {
            return null;
        }

        string[] names = { config.keyboard_layout };
        if (Regex.match_simple ("^[A-Za-z0-9_-]+$", config.keyboard_variant)) {
            names = { config.keyboard_layout + "-" + config.keyboard_variant, config.keyboard_layout };
        }

        foreach (unowned string name in names) {
            if (GLib.FileUtils.test ("%s/%s.map.gz".printf (KEYMAPS_DIR, name), GLib.FileTest.EXISTS)) {
                return name;
            }
        }

        return null;
    }

    /**
     * Creates the temporary download directory in the mounted root and points the live system's /var/tmp at it:
     * bootc (through the skopeo proxy it starts in the host mount namespace) unpacks layers there.
     * The directory is bind mounted onto itself because bootc only accepts a root that holds nothing but mount points.
     */
    private void setup_scratch () throws GLib.Error {
        // Left behind by an install that was interrupted, on a root partition that was not reformatted
        remove_scratch_dir ();

        string tmp = scratch_dir () + "/tmp";
        GLib.DirUtils.create_with_parents (scratch_dir (), 0700);
        run_checked ({ "mount", "--bind", scratch_dir (), scratch_dir () });
        scratch_mounted = true;
        GLib.DirUtils.create_with_parents (tmp, 0755);
        GLib.FileUtils.chmod (tmp, 01777);
        run_checked ({ "mount", "--bind", tmp, "/var/tmp" });
    }

    /** Releases the temporary directory and deletes it. The root filesystem must be mounted and writable. */
    private void remove_scratch () {
        string ignored;
        if (containers_mounted) {
            run ({ "umount", "--recursive", CONTAINERS_DIR }, null, out ignored);
            containers_mounted = false;
        }

        if (scratch_mounted) {
            run ({ "umount", "--recursive", "/var/tmp" }, null, out ignored);
            run ({ "umount", "--recursive", scratch_dir () }, null, out ignored);
            scratch_mounted = false;
            remove_scratch_dir ();
        }
    }

    private void remove_scratch_dir () {
        if (!GLib.FileUtils.test (scratch_dir (), GLib.FileTest.IS_DIR)) {
            return;
        }

        string output;
        if (run ({ "rm", "--recursive", "--force", "--one-file-system", scratch_dir () }, null, out output) != 0) {
            emit_log (LogLevel.WARN, "Could not delete the temporary download directory %s: %s".printf (scratch_dir (), output.strip ()));
        }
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

    private void prepare_custom_layout (Mount[] mounts, LuksCredentials[] credentials, string? password, bool tpm_unlock, out LuksSpec[] luks) throws GLib.Error {
        LuksSpec[] specs = {};
        luks = {};
        emit_status (Step.PARTITION, 0);

        string root = "";
        string boot = "";
        string efi = "";

        foreach (unowned Mount m in mounts) {
            if (m.filesystem == FileSystem.SWAP) {
                if (m.should_format ()) {
                    string ignored;
                    run ({ "swapoff", m.partition_path }, null, out ignored);
                    run_checked ({ "mkswap", "--force", "--label", "swap", m.partition_path });
                }

                continue;
            }

            string path = m.partition_path;
            if (m.mount_point == "/" && password != null) {
                run_checked ({ "wipefs", "--all", "--force", path });
                specs += create_root_container (path, password, tpm_unlock);
                path = "/dev/mapper/" + ROOT_MAPPER;
            }

            if (m.should_format ()) {
                emit_log (LogLevel.INFO, "Formatting %s as %s".printf (path, m.filesystem.to_string ()));
                format (path, m.filesystem, m.mount_point);
            }

            switch (m.mount_point) {
                case "/": root = path; break;
                case "/boot": boot = m.partition_path; break;
                case "/boot/efi": efi = m.partition_path; break;
            }
        }

        // A root that was already encrypted, and unlocked by the person installing
        if (password == null && root.has_prefix ("/dev/mapper/")) {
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

    private static bool enforces_signatures () {
        string contents;
        try {
            GLib.FileUtils.get_contents (SIGNATURE_POLICY, out contents);
        } catch (GLib.Error e) {
            return false;
        }

        return contents.contains ("\"ghcr.io/oculus-desktop/os-image\"");
    }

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
            // The download lives on the target, so bootc could not remount it read-only; cleanup() trims and unmounts
            "--skip-finalize",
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
            if (spec.tpm) {
                bootc_args += "--karg";
                bootc_args += "rd.luks.options=%s=tpm2-device=auto".printf (spec.uuid);
            }
        }

        string? keymap = luks.length > 0 ? console_keymap (config) : null;
        if (keymap != null) {
            bootc_args += "--karg";
            bootc_args += "rd.vconsole.keymap=" + keymap;
        }

        // Record on the new system that updates must be signed. bootc refuses the flag unless the policy requires
        // signatures, so ask only when this live system, built from the same OS image, ships such a policy.
        if (enforces_signatures ()) {
            bootc_args += "--enforce-container-sigpolicy";
        }

        bootc_args += "/target";

        setup_scratch ();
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
        podman += CONTAINERS_DIR + ":/var/lib/containers";
        podman += "-v";
        podman += SYSROOT + ":/target";

        podman += imgref;
        foreach (unowned string arg in bootc_args) {
            podman += arg;
        }

        emit_log (LogLevel.INFO, "Deploying %s".printf (imgref));
        string[] hidden = hide_other_efi_partitions ();
        try {
            stream (podman, Step.EXTRACT, 45, 100);
        } finally {
            foreach (unowned string partition in hidden) {
                set_partition_type (partition, ESP_TYPE_GUID);
            }
        }

        emit_status (Step.CONFIGURE, 0);
        configure_system (config);
        add_boot_menu_entries ();
        emit_status (Step.CONFIGURE, 100);

        emit_status (Step.BOOTLOADER, 0);
        cleanup (true);
        emit_status (Step.BOOTLOADER, 90);
    }

    /*
     * The boot loader installer takes the first EFI partition of the drive, whichever one is mounted. So that
     * it takes the chosen one, any other is given another type while it runs: otherwise a second system's
     * EFI partition would be written to instead. Returns what to change back, as "disk number".
     */
    private string[] hide_other_efi_partitions () throws GLib.Error {
        string ours;
        if (run ({ "findmnt", "--noheadings", "--output", "SOURCE", SYSROOT + "/boot/efi" }, null, out ours) != 0) {
            return {};
        }

        ours = ours.strip ();
        string output;
        run_checked ({ "lsblk", "--noheadings", "--paths", "--pairs", "--output", "PATH,PKNAME,PARTN,PARTTYPE" }, null, out output);
        var line = new Regex ("^PATH=\"([^\"]*)\" PKNAME=\"([^\"]*)\" PARTN=\"([^\"]*)\" PARTTYPE=\"([^\"]*)\"$");

        string disk = "";
        foreach (unowned string row in output.split ("\n")) {
            MatchInfo match;
            if (line.match (row, 0, out match)) {
                if (match.fetch (1) == ours) {
                    disk = match.fetch (2);
                }
            }
        }

        string[] hidden = {};
        foreach (unowned string row in output.split ("\n")) {
            MatchInfo match;
            if (line.match (row, 0, out match)) {
                if (disk != "" && match.fetch (2) == disk && match.fetch (1) != ours && match.fetch (4).down () == ESP_TYPE_GUID) {
                    var partition = "%s %s".printf (disk, match.fetch (3));
                    set_partition_type (partition, BASIC_DATA_TYPE_GUID);
                    hidden += partition;
                }
            }
        }

        return hidden;
    }

    private void set_partition_type (string partition, string type) {
        var parts = partition.split (" ");
        string ignored;
        // The drive is in use, and only the type changes, so the kernel need not read the table again
        if (run ({ "sfdisk", "--no-reread", "--force", "--part-type", parts[0], parts[1], type }, null, out ignored) != 0) {
            emit_log (LogLevel.WARN, "Could not set the type of partition %s on %s".printf (parts[1], parts[0]));
        }

        run ({ "udevadm", "trigger", "--settle", "--subsystem-match=block" }, null, out ignored);
    }

    /** Downloads the image into the container storage in the temporary directory. */
    private void pull_image (string imgref) throws GLib.Error {
        check_free_space ();

        string storage = scratch_dir () + "/containers";
        GLib.DirUtils.create_with_parents (storage, 0755);
        GLib.DirUtils.create_with_parents (CONTAINERS_DIR, 0755);
        run_checked ({ "mount", "--bind", storage, CONTAINERS_DIR });
        containers_mounted = true;

        emit_log (LogLevel.INFO, "Downloading %s".printf (imgref));
        try {
            stream ({ "podman", "pull", imgref }, Step.EXTRACT, 0, 45);
        } catch (GLib.Error e) {
            // The raw c/storage error ("exhausting input failed ... no space left on device") says nothing about
            // which disk is full or what to do about it.
            string free;
            if (run ({ "df", "--block-size=1M", "--output=avail", SYSROOT }, null, out free) == 0) {
                emit_log (LogLevel.ERROR, "Disk space left after the failed download: %s MiB".printf (free.replace ("Avail", "").strip ()));
            }

            throw e;
        }
    }

    private static string scratch_dir () {
        return SYSROOT + SCRATCH_NAME;
    }

    private bool scratch_mounted = false;
    private bool containers_mounted = false;

    /** Fails with a readable message instead of a c/storage "no space left on device" halfway through the pull. */
    private void check_free_space () throws GLib.Error {
        var info = GLib.File.new_for_path (SYSROOT).query_filesystem_info (GLib.FileAttribute.FILESYSTEM_FREE);
        uint64 free_mib = info.get_attribute_uint64 (GLib.FileAttribute.FILESYSTEM_FREE) / (1024 * 1024);
        if (free_mib < REQUIRED_FREE_MIB) {
            throw new GLib.IOError.FAILED (
                "Not enough space to download and install the system: %s MiB free, %s MiB needed".printf (free_mib.to_string (), REQUIRED_FREE_MIB.to_string ())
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
     * Offers the other systems on the internal drives in the boot menu. Never fails the installation: they
     * stay startable from the firmware's own menu.
     */
    private void add_boot_menu_entries () {
        try {
            string output;
            run_checked ({ "lsblk", "--noheadings", "--paths", "--pairs", "--output", "PATH,PKNAME,UUID,PARTTYPE" }, null, out output);

            // The installation medium has a loader of its own
            string medium = "";
            string source;
            string parent = "";
            if (run ({ "findmnt", "--noheadings", "--output", "SOURCE", "/run/initramfs/live" }, null, out source) == 0
                && run ({ "lsblk", "--noheadings", "--paths", "--output", "PKNAME", source.strip () }, null, out parent) == 0) {
                medium = parent.strip ();
            }

            string ours = "";
            string esp_source;
            if (run ({ "findmnt", "--noheadings", "--output", "UUID", SYSROOT + "/boot/efi" }, null, out esp_source) == 0) {
                ours = esp_source.strip ();
            }

            var line = new Regex ("^PATH=\"([^\"]*)\" PKNAME=\"([^\"]*)\" UUID=\"([^\"]*)\" PARTTYPE=\"([^\"]*)\"$");
            DualBoot.System[] systems = {};
            foreach (unowned string row in output.split ("\n")) {
                MatchInfo match;
                if (!line.match (row, 0, out match) || match.fetch (4).down () != ESP_TYPE_GUID
                    || (medium != "" && match.fetch (2) == medium)) {
                    continue;
                }

                string dir = GLib.DirUtils.make_tmp ("oculus-esp-XXXXXX");
                string ignored;
                if (run ({ "mount", "-o", "ro,nosuid,nodev,noexec", match.fetch (1), dir }, null, out ignored) == 0) {
                    foreach (var system in DualBoot.find_systems (dir, match.fetch (3), match.fetch (3) == ours)) {
                        systems += system;
                    }

                    run ({ "umount", dir }, null, out ignored);
                }

                GLib.DirUtils.remove (dir);
            }

            if (systems.length == 0) {
                return;
            }

            foreach (unowned DualBoot.System system in systems) {
                emit_log (LogLevel.INFO, "Adding %s to the boot menu".printf (system.loader));
            }

            string ignored;
            run ({ "mount", "-o", "remount,rw", SYSROOT + "/boot" }, null, out ignored);
            GLib.FileUtils.set_contents (SYSROOT + "/boot/grub2/custom.cfg", DualBoot.menu_config (systems));
            label_file (SYSROOT + "/boot/grub2/custom.cfg", "boot_t");

            foreach (unowned DualBoot.System system in systems) {
                if (system.loader == "/" + DualBoot.WINDOWS_LOADER) {
                    keep_local_time ();
                    break;
                }
            }
        } catch (GLib.Error e) {
            emit_log (LogLevel.WARN, "Could not add other systems to the boot menu: %s".printf (e.message));
        }
    }

    /* Windows expects the hardware clock to hold local time, and would be hours off with UTC */
    private void keep_local_time () throws GLib.Error {
        string? deployment = find_deployment ();
        if (deployment != null) {
            GLib.FileUtils.set_contents (deployment + "/etc/adjtime", "0.0 0 0.0\n0\nLOCAL\n");
            label_file (deployment + "/etc/adjtime", "adjtime_t");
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

        if (scratch_mounted) {
            // Writable again: bootc or a failed install may have left the root filesystem read-only
            run ({ "mount", "-o", "remount,rw", SYSROOT }, null, out ignored);
        }

        remove_scratch ();

        if (installed) {
            // What `bootc install` would have done without --skip-finalize: trim, then leave the filesystems clean
            run ({ "fstrim", SYSROOT }, null, out ignored);
        }

        run ({ "sync" }, null, out ignored);
        string output;
        if (run ({ "umount", "--recursive", SYSROOT }, null, out output) != 0 && installed) {
            emit_log (LogLevel.WARN, "Could not unmount the new system: %s".printf (output.strip ()));
        }

        foreach (unowned string mapper in opened_mappers) {
            run ({ "cryptsetup", "close", mapper }, null, out ignored);
        }

        opened_mappers = {};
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
