/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The daemon, driven over D-Bus through the application's own proxy, with fake partitioning programs */
namespace InstallerTests {
    private class Outcome {
        public bool finished = false;
        public bool failed = false;
        public InstallerDaemon.Step step;
        public string log = "";
        public InstallerDaemon.Step[] steps = {};
    }

    private Outcome current;

    /* The daemon's proxy can't be disconnected from, so it is listened to once, on behalf of the install going on */
    private void listen () {
        current = new Outcome ();
        daemon ().on_status.connect ((status) => {
            current.steps += status.step;
            if (status.step == InstallerDaemon.Step.BOOTLOADER && status.percent == 100) {
                current.finished = true;
            }
        });
        daemon ().on_error.connect ((failure) => {
            current.failed = true;
            current.step = failure.step;
            current.finished = true;
        });
        daemon ().on_log_message.connect ((level, message) => {
            current.log += "%s\n".printf (message);
        });
    }

    private Installer.Daemon daemon () {
        return Installer.Daemon.get_default ();
    }

    private InstallerDaemon.InstallConfig config () {
        return InstallerDaemon.InstallConfig () {
            hostname = "test-host", keyboard_layout = "de", keyboard_variant = "nodeadkeys", lang = "de_DE",
            modify_boot_order = true, install_drivers = false
        };
    }

    /* Starts an install and waits until it says it is done or that it failed; returns the refusal, if refused */
    private string? install (Outcome outcome, string disk, InstallerDaemon.Mount[]? mounts,
                             InstallerDaemon.LuksCredentials[] credentials, bool encrypt, string password, bool tpm) {
        current = outcome;

        string? refusal = null;
        bool replied = false;
        if (mounts == null) {
            daemon ().install_with_default_disk_layout.begin (config (), disk, encrypt, password, tpm, (obj, res) => {
                try {
                    daemon ().install_with_default_disk_layout.end (res);
                } catch (Error e) {
                    refusal = e.message;
                }
                replied = true;
            });
        } else {
            daemon ().install_with_custom_disk_layout.begin (config (), mounts, credentials, encrypt, password, tpm, (obj, res) => {
                try {
                    daemon ().install_with_custom_disk_layout.end (res);
                } catch (Error e) {
                    refusal = e.message;
                }
                replied = true;
            });
        }

        wait_until (() => replied, "the reply");
        if (refusal == null) {
            wait_until (() => outcome.finished, "the end of the install");
        }

        // Let the daemon forget that it is installing
        run_for (100);
        current = new Outcome ();
        return refusal;
    }

    private InstallerDaemon.Mount mount (string path, string point, InstallerDaemon.FileSystem fs, bool format) {
        return InstallerDaemon.Mount () {
            partition_path = path, parent_disk = "/dev/oculustest0", mount_point = point, sectors = 100000000,
            sector_size = 512, filesystem = fs, flags = format ? InstallerDaemon.MountFlags.FORMAT : 0
        };
    }

    private InstallerDaemon.DiskInfo disks (bool partitions) {
        InstallerDaemon.DiskInfo? result = null;
        daemon ().get_disks.begin (partitions, (obj, res) => {
            try {
                result = daemon ().get_disks.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => result != null, "the disks");
        return result;
    }

    private bool tpm_available () {
        bool? result = null;
        daemon ().get_tpm_unlock_available.begin ((obj, res) => {
            try {
                result = daemon ().get_tpm_unlock_available.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => result != null, "the security chip");
        return result;
    }

    private void secure_boot (bool on) {
        // Four bytes of attributes, then the value
        try {
            FileUtils.set_data (path_in ("secureboot"), { 6, 0, 0, 0, on ? 1 : 0 });
        } catch (FileError e) {
            error (e.message);
        }
    }

    private void test_machine_facts () {
        assert_cmpint (daemon ().bootloader_detect (), CompareOperator.EQ, InstallerDaemon.PartitionTable.GPT);
        DirUtils.remove (path_in ("firmware"));
        assert_cmpint (daemon ().bootloader_detect (), CompareOperator.EQ, InstallerDaemon.PartitionTable.MSDOS);
        DirUtils.create (path_in ("firmware"), 0700);

        uint64 minimum = 0;
        daemon ().get_minimum_disk_size.begin ((obj, res) => {
            try {
                minimum = daemon ().get_minimum_disk_size.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => minimum != 0, "the size");
        assert_true (minimum == (uint64) (512 + 1024 + 28672) * 1024 * 1024);

        FileUtils.remove (path_in ("secureboot"));
        assert_false (tpm_available ());
        secure_boot (false);
        assert_false (tpm_available ());
        secure_boot (true);
        assert_true (tpm_available ());
        behave ("systemd-analyze", "exit 1");
        assert_false (tpm_available ());
    }

    private void test_disks_name_other_systems () {
        put (path_in ("fs/oculustest0p2/etc/os-release"), "ID=fedora\nPRETTY_NAME=\"Fedora Linux 45\"\nID_LIKE=\"rhel\"\n");
        put (path_in ("fs/oculustest0p3/root/ostree/deploy/default/deploy/abc.0/usr/lib/os-release"),
             "ID=oculus\nPRETTY_NAME=\"Oculus\"\n");
        put (path_in ("fs/oculustest0p4/Windows/System32/kernel32.dll"), "x");
        // A link out of the probed filesystem must not be followed to the host's own release file
        DirUtils.create_with_parents (path_in ("fs/oculustest0p6/etc"), 0755);
        FileUtils.symlink ("/etc/os-release", path_in ("fs/oculustest0p6/etc/os-release"));

        var found = disks (true).physical_disks;
        assert_cmpint (found.length, CompareOperator.EQ, 3);
        var parts = found[0].partitions;
        assert_cmpstr (parts[0].os_id, CompareOperator.EQ, "");
        assert_cmpstr (parts[1].os_name, CompareOperator.EQ, "Fedora Linux 45");
        assert_cmpstr (parts[1].os_id_like, CompareOperator.EQ, "rhel");
        assert_cmpstr (parts[2].os_id, CompareOperator.EQ, "oculus");
        assert_cmpstr (parts[3].os_name, CompareOperator.EQ, "Windows");
        assert_cmpstr (parts[4].os_id, CompareOperator.EQ, "");
        assert_true ("mount -o ro,nosuid,nodev,noexec,noload /dev/oculustest0p2" in calls ());
        assert_true ("mount -t ntfs3 -o ro,nosuid,nodev,noexec /dev/oculustest0p4" in calls ());

        assert_cmpint (disks (false).physical_disks[0].partitions.length, CompareOperator.EQ, 0);
    }

    private void test_default_layout () {
        put (path_in ("keymaps/de-nodeadkeys.map.gz"), "x");
        put (path_in ("policy.json"), "{\"ghcr.io/oculus-desktop/os-image\": []}");
        put (path_in ("imgref"), "ghcr.io/oculus-desktop/os-image:27.0\n");

        var outcome = new Outcome ();
        assert_null (install (outcome, "/dev/oculustest0", null, {}, false, "", false));
        assert_false (outcome.failed);

        var ran = calls ();
        assert_true ("sgdisk --zap-all /dev/oculustest0" in ran);
        assert_true ("--typecode=1:EF00" in ran);
        assert_true ("--typecode=3:8300" in ran);
        assert_true ("mkfs.fat -F 32 -n EFI /dev/oculustest0p1" in ran);
        assert_true ("mkfs.btrfs --force --label oculus-root /dev/oculustest0p3" in ran);
        assert_true ("podman pull ghcr.io/oculus-desktop/os-image:27.0" in ran);
        assert_true ("--root-mount-spec UUID=root-uuid-1" in ran);
        assert_true ("--boot-mount-spec UUID=boot-uuid-1" in ran);
        assert_true ("--enforce-container-sigpolicy" in ran);
        assert_false ("rd.luks" in ran);
        // The other EFI partition of the drive is hidden from the boot loader installer and then put back
        assert_true ("sfdisk --no-reread --force --part-type /dev/oculustest0 5 ebd0a0a2" in ran);
        assert_true ("sfdisk --no-reread --force --part-type /dev/oculustest0 5 c12a7328" in ran);

        var etc = path_in ("sysroot/ostree/deploy/default/deploy/abc123.0/etc/");
        assert_cmpstr (slurp (etc + "locale.conf"), CompareOperator.EQ, "LANG=de_DE.UTF-8\n");
        assert_cmpstr (slurp (etc + "vconsole.conf"), CompareOperator.EQ, "KEYMAP=de\nXKBLAYOUT=de\nXKBVARIANT=nodeadkeys\n");
        assert_cmpstr (slurp (etc + "hostname"), CompareOperator.EQ, "test-host\n");
        // Windows was found on the other drive, and nothing on the installation medium
        var menu = slurp (path_in ("sysroot/boot/grub2/custom.cfg"));
        assert_true ("menuentry 'Windows'" in menu);
        assert_true ("BBBB-0002" in menu);
        assert_false ("CCCC-0003" in menu);
        assert_true ("LOCAL" in slurp (etc + "adjtime"));
        assert_false (FileUtils.test (path_in ("sysroot/.oculus-scratch"), FileTest.EXISTS));
    }

    private void test_security_chip () {
        secure_boot (true);
        put (path_in ("keymaps/de.map.gz"), "x");
        FileUtils.remove (path_in ("keymaps/de-nodeadkeys.map.gz"));

        var outcome = new Outcome ();
        assert_null (install (outcome, "/dev/oculustest0", null, {}, true, "", true));
        assert_false (outcome.failed);
        var ran = calls ();
        assert_true ("cryptsetup luksAddKey" in ran);
        assert_true ("systemd-cryptenroll --unlock-key-file=" in ran);
        assert_true ("cryptsetup luksRemoveKey" in ran);
        assert_true ("rd.luks.options=11111111-2222-3333-4444-555555555555=tpm2-device=auto" in ran);
        assert_true ("rd.vconsole.keymap=de " in ran);
        assert_true ("cryptsetup close oculus-root" in ran);
        assert_false (FileUtils.test (path_in ("keys/setup-key"), FileTest.EXISTS));

        string? key = null;
        daemon ().get_recovery_key.begin ((obj, res) => {
            try {
                key = daemon ().get_recovery_key.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => key != null, "the recovery key");
        assert_cmpint (key.split (" ").length, CompareOperator.EQ, 20);
        assert_true (key.has_prefix ("word"));
        // Never in a log
        assert_false (key in outcome.log);
        assert_false (key in ran);
    }

    private void test_password () {
        var outcome = new Outcome ();
        assert_null (install (outcome, "/dev/oculustest0", null, {}, true, "correct horse", false));
        assert_false (outcome.failed);
        assert_true ("--typecode=3:8309" in calls ());
        assert_true ("mkfs.btrfs --force --label oculus-root /dev/mapper/oculus-root" in calls ());
        assert_cmpstr (slurp (path_in ("passwords")), CompareOperator.EQ, "correct horse\ncorrect horse\n");
        assert_false ("correct horse" in calls ());
    }

    private void test_custom_layout () {
        InstallerDaemon.Mount[] mounts = {
            mount ("/dev/oculustest0p1", "/boot/efi", InstallerDaemon.FileSystem.FAT32, true),
            mount ("/dev/oculustest0p2", "/boot", InstallerDaemon.FileSystem.EXT4, true),
            mount ("/dev/oculustest0p3", "/", InstallerDaemon.FileSystem.XFS, true),
            mount ("/dev/oculustest0p4", "swap", InstallerDaemon.FileSystem.SWAP, true)
        };
        var outcome = new Outcome ();
        assert_null (install (outcome, "", mounts, {}, false, "", false));
        assert_false (outcome.failed);
        var ran = calls ();
        assert_true ("mkfs.fat -F 32 -n EFI /dev/oculustest0p1" in ran);
        assert_true ("mkfs.ext4 -F -L boot /dev/oculustest0p2" in ran);
        assert_true ("mkfs.xfs -f -L oculus-root /dev/oculustest0p3" in ran);
        assert_true ("mkswap --force --label swap /dev/oculustest0p4" in ran);
        assert_false ("sgdisk" in ran);

        // Encrypting the chosen root
        reset_machine ();
        outcome = new Outcome ();
        assert_null (install (outcome, "", mounts, {}, true, "secret words", false));
        assert_false (outcome.failed);
        assert_true ("mkfs.xfs -f -L oculus-root /dev/mapper/oculus-root" in calls ());
        assert_true ("rd.luks.name=11111111-2222-3333-4444-555555555555=oculus-root" in calls ());

        // A root that was encrypted already, and unlocked by the person installing
        reset_machine ();
        mounts[2] = mount ("/dev/mapper/data", "/", InstallerDaemon.FileSystem.BTRFS, false);
        InstallerDaemon.LuksCredentials[] credentials = {
            InstallerDaemon.LuksCredentials () { device = "/dev/oculustest0p3", pv = "data", password = "x" }
        };
        outcome = new Outcome ();
        assert_null (install (outcome, "", mounts, credentials, false, "", false));
        assert_false (outcome.failed);
        assert_true ("rd.luks.name=11111111-2222-3333-4444-555555555555=data" in calls ());
        assert_false ("mkfs.btrfs" in calls ());

        reset_machine ();
        outcome = new Outcome ();
        assert_null (install (outcome, "", mounts, {}, false, "", false));
        assert_true (outcome.failed);
        assert_true ("was not unlocked" in outcome.log);
    }

    private void test_failures () {
        behave ("mkfs.ext4", "echo broken; exit 3");
        var outcome = new Outcome ();
        assert_null (install (outcome, "/dev/oculustest0", null, {}, false, "", false));
        assert_true (outcome.failed);
        assert_true ("mkfs.ext4 failed (3): broken" in outcome.log);
        assert_false ("podman" in calls ());

        reset_machine ();
        behave ("podman", "echo 'no space left on device'; exit 125");
        outcome = new Outcome ();
        assert_null (install (outcome, "/dev/oculustest0", null, {}, true, "pw", false));
        assert_true (outcome.failed);
        assert_true ("Disk space left after the failed download: 1234 MiB" in outcome.log);
        assert_true ("umount --recursive " + path_in ("sysroot") in calls ());
        assert_true ("cryptsetup close oculus-root" in calls ());

        reset_machine ();
        InstallerDaemon.BootcBackend.REQUIRED_FREE_MIB = uint64.MAX / 2;
        outcome = new Outcome ();
        assert_null (install (outcome, "/dev/oculustest0", null, {}, false, "", false));
        InstallerDaemon.BootcBackend.REQUIRED_FREE_MIB = 1;
        assert_true (outcome.failed);
        assert_true ("Not enough space" in outcome.log);
        assert_false ("podman pull" in calls ());

        // Other systems that can't be listed don't stop the install
        reset_machine ();
        behave ("podman", """[ "$1" = run ] && mkdir -p "$FAKE/sysroot/boot"; rm -rf "$FAKE/sysroot/ostree" """);
        outcome = new Outcome ();
        assert_null (install (outcome, "/dev/oculustest0", null, {}, false, "", false));
        assert_false (outcome.failed);
        assert_true ("Could not locate the deployment" in outcome.log);
        assert_true ("Could not add other systems" in outcome.log);
    }

    private void refused (string because, string disk, InstallerDaemon.Mount[]? mounts, bool encrypt, string password, bool tpm) {
        var refusal = install (new Outcome (), disk, mounts, {}, encrypt, password, tpm);
        assert_nonnull (refusal);
        if (!(because in refusal)) {
            error ("Refused with \"%s\", not \"%s\"", refusal, because);
        }
    }

    private void test_refusals () {
        polkit.allow = false;
        refused ("Not authorized", "/dev/oculustest0", null, false, "", false);
        assert_cmpstr (polkit.asked, CompareOperator.EQ, "com.oculusdesktop.installer.install");
        polkit.allow = true;

        DirUtils.remove (path_in ("firmware"));
        refused ("requires UEFI", "/dev/oculustest0", null, false, "", false);
        DirUtils.create (path_in ("firmware"), 0700);

        behave ("curl", "exit 6");
        refused ("no internet connection", "/dev/oculustest0", null, false, "", false);
        reset_machine ();

        refused ("Invalid disk path", "/etc/passwd", null, false, "", false);
        refused ("Invalid disk path", "/dev/../sda", null, false, "", false);
        refused ("not a disk that can be installed to", "/dev/oculusother", null, false, "", false);
        refused ("password is required", "/dev/oculustest0", null, true, "", false);
        secure_boot (false);
        refused ("needs a TPM", "/dev/oculustest0", null, true, "", true);

        var efi = mount ("/dev/oculustest0p1", "/boot/efi", InstallerDaemon.FileSystem.FAT32, false);
        var boot = mount ("/dev/oculustest0p2", "/boot", InstallerDaemon.FileSystem.EXT4, false);
        var rootfs = mount ("/dev/oculustest0p3", "/", InstallerDaemon.FileSystem.BTRFS, true);
        refused ("Invalid partition path", "", { mount ("/tmp/x", "/", InstallerDaemon.FileSystem.BTRFS, true) }, false, "", false);
        refused ("must be btrfs, xfs or ext4", "", { efi, mount ("/dev/oculustest0p3", "/", InstallerDaemon.FileSystem.NTFS, false) }, false, "", false);
        refused ("must be FAT32", "", { rootfs, mount ("/dev/oculustest0p1", "/boot/efi", InstallerDaemon.FileSystem.EXT4, false) }, false, "", false);
        refused ("only /, /boot and /boot/efi", "", { efi, rootfs, mount ("/dev/oculustest0p4", "/home", InstallerDaemon.FileSystem.EXT4, false) }, false, "", false);
        refused ("are required", "", { rootfs }, false, "", false);
        refused ("requires an unencrypted /boot", "", { efi, mount ("/dev/mapper/data", "/", InstallerDaemon.FileSystem.BTRFS, false) }, false, "", false);
        refused ("needs a separate /boot", "", { efi, rootfs }, true, "pw", false);
        refused ("that is formatted", "", { efi, boot, mount ("/dev/oculustest0p3", "/", InstallerDaemon.FileSystem.BTRFS, false) }, true, "pw", false);
        behave ("blockdev", "echo 1000000000");
        refused ("at least 28 GiB", "", { efi, rootfs }, false, "", false);
        assert_false ("wipefs" in calls ());
    }

    private void test_busy () {
        behave ("podman", "[ \"$1\" = pull ] && while [ ! -f \"$FAKE/go\" ]; do sleep 0.05; done");
        bool started = false;
        daemon ().install_with_default_disk_layout.begin (config (), "/dev/oculustest0", false, "", false, (obj, res) => {
            try {
                daemon ().install_with_default_disk_layout.end (res);
            } catch (Error e) {
                error (e.message);
            }
            started = true;
        });
        wait_until (() => started && "podman pull" in calls (), "the download");

        refused ("already running", "/dev/oculustest0", null, false, "", false);
        // Disks are not probed while installing
        var mounted = calls ().split ("\nmount -o ro").length;
        disks (true);
        assert_cmpint (calls ().split ("\nmount -o ro").length, CompareOperator.EQ, mounted);

        put (path_in ("go"), "");
        wait_until (() => "umount --recursive " + path_in ("sysroot") + "\n" in calls ().substring (calls ().index_of ("fstrim") + 1)
                          && "fstrim" in calls (), "the end");
        run_for (100);
        FileUtils.remove (path_in ("go"));
    }

    private int decrypt (string path, string pv, string password) {
        int? result = null;
        daemon ().decrypt_partition.begin (path, pv, password, (obj, res) => {
            try {
                result = daemon ().decrypt_partition.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => result != null, "the decryption");
        return result;
    }

    private void test_decrypt () {
        assert_cmpint (decrypt ("/etc/shadow", "data", "x"), CompareOperator.EQ, 6);
        assert_cmpint (decrypt ("/dev/null", "../data", "x"), CompareOperator.EQ, 6);
        assert_cmpint (decrypt ("/dev/null", "data", ""), CompareOperator.EQ, 3);
        assert_cmpint (decrypt ("/dev/oculusabsent", "data", "x"), CompareOperator.EQ, 6);
        assert_cmpstr (calls (), CompareOperator.EQ, "");
        assert_cmpint (decrypt ("/dev/null", "data", "open sesame"), CompareOperator.EQ, 0);
        assert_true ("cryptsetup open --type luks --key-file=- /dev/null data" in calls ());
        behave ("cryptsetup", "cat > /dev/null; exit 2");
        assert_cmpint (decrypt ("/dev/null", "data", "wrong"), CompareOperator.EQ, 4);

        InstallerDaemon.Disk? device = null;
        string? failure = null;
        daemon ().get_logical_device.begin ("data", (obj, res) => {
            try {
                device = daemon ().get_logical_device.end (res);
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => device != null, "the device");
        assert_cmpstr (device.device_path, CompareOperator.EQ, "/dev/mapper/data");
        assert_cmpint ((int) device.sectors, CompareOperator.EQ, 2048);
        assert_cmpint (device.partitions[0].filesystem, CompareOperator.EQ, InstallerDaemon.FileSystem.EXT4);

        put (path_in ("mapper.json"), "{\"blockdevices\":[]}");
        string[] names = { "data", "bad name" };
        foreach (unowned var name in names) {
            failure = null;
            daemon ().get_logical_device.begin (name, (obj, res) => {
                try {
                    daemon ().get_logical_device.end (res);
                    failure = "";
                } catch (Error e) {
                    failure = e.message;
                }
            });
            wait_until (() => failure != null, "the refusal");
            assert_true ((name == "data" ? "Couldn't find" : "Invalid device name") in failure);
        }
    }

    private void test_demo_mode () {
        string? failure = null;
        daemon ().set_demo_mode_locale.begin ("sr_RS@latin", (obj, res) => {
            try {
                daemon ().set_demo_mode_locale.end (res);
                failure = "";
            } catch (Error e) {
                failure = e.message;
            }
        });
        wait_until (() => failure != null, "the locale");
        assert_cmpstr (slurp (path_in ("locale.conf")), CompareOperator.EQ, "LANG=sr_RS.UTF-8@latin\n");

        failure = null;
        daemon ().set_demo_mode_locale.begin ("de\nLC_ALL=x", (obj, res) => {
            try {
                daemon ().set_demo_mode_locale.end (res);
                failure = "";
            } catch (Error e) {
                failure = e.message;
            }
        });
        wait_until (() => failure != null, "the refusal");
        assert_true ("Invalid locale" in failure);

        bool done = false;
        daemon ().trigger_demo_mode.begin ((obj, res) => {
            try {
                daemon ().trigger_demo_mode.end (res);
            } catch (Error e) {
                error (e.message);
            }
            done = true;
        });
        wait_until (() => done, "demo mode");
        assert_cmpstr (slurp (path_in ("run/demo-mode")), CompareOperator.EQ, "1\n");
    }

    private void set_up_backend (void* fixture) {
        set_up_machine ();
    }

    private void tear_down_backend (void* fixture) {
        tear_down_machine ();
    }

    private void add_backend_tests () {
        listen ();
        var suite = new TestSuite ("backend");
        suite.add (new TestCase ("machine-facts", set_up_backend, (fixture) => test_machine_facts (), tear_down_backend));
        suite.add (new TestCase ("other-systems", set_up_backend, (fixture) => test_disks_name_other_systems (), tear_down_backend));
        suite.add (new TestCase ("default-layout", set_up_backend, (fixture) => test_default_layout (), tear_down_backend));
        suite.add (new TestCase ("security-chip", set_up_backend, (fixture) => test_security_chip (), tear_down_backend));
        suite.add (new TestCase ("password", set_up_backend, (fixture) => test_password (), tear_down_backend));
        suite.add (new TestCase ("custom-layout", set_up_backend, (fixture) => test_custom_layout (), tear_down_backend));
        suite.add (new TestCase ("failures", set_up_backend, (fixture) => test_failures (), tear_down_backend));
        suite.add (new TestCase ("refusals", set_up_backend, (fixture) => test_refusals (), tear_down_backend));
        suite.add (new TestCase ("busy", set_up_backend, (fixture) => test_busy (), tear_down_backend));
        suite.add (new TestCase ("decrypt", set_up_backend, (fixture) => test_decrypt (), tear_down_backend));
        suite.add (new TestCase ("demo-mode", set_up_backend, (fixture) => test_demo_mode (), tear_down_backend));
        TestSuite.get_root ().add_suite ((owned) suite);
    }
}
