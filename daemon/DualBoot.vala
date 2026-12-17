/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Boot menu entries for the other operating systems found on the EFI partitions */
namespace InstallerDaemon.DualBoot {
    public const string WINDOWS_LOADER = "EFI/Microsoft/Boot/bootmgfw.efi";

    // The directories under EFI/ that distributions install their loader into, and what to call them
    private const string[] LINUX_DIRS = {
        "almalinux", "Almalinux", "arch", "centos", "Debian", "debian", "fedora", "Linux", "manjaro", "Manjaro",
        "neon", "opensuse", "Pop_OS", "redhat", "rocky", "Rocky", "steamos", "ubuntu", "zorin"
    };

    public struct System {
        string name;
        string filesystem_uuid;
        string loader;
    }

    /**
     * The systems whose loaders are on one mounted EFI partition. On the partition Oculus Desktop was installed
     * to, EFI/fedora is Oculus Desktop itself.
     */
    public System[] find_systems (string mount_dir, string filesystem_uuid, bool ours) {
        System[] systems = {};
        if (GLib.FileUtils.test (GLib.Path.build_filename (mount_dir, WINDOWS_LOADER), EXISTS)) {
            systems += System () { name = "Windows", filesystem_uuid = filesystem_uuid, loader = "/" + WINDOWS_LOADER };
        }

        string[] seen = {};
        foreach (unowned string dir in LINUX_DIRS) {
            // VFAT ignores case, so both spellings find the same directory
            if ((ours && dir == "fedora") || dir.down () in seen) {
                continue;
            }

            foreach (unowned string file in new string[] { "shimx64.efi", "grubx64.efi" }) {
                var relative = "EFI/%s/%s".printf (dir, file);
                if (GLib.FileUtils.test (GLib.Path.build_filename (mount_dir, relative), EXISTS)) {
                    seen += dir.down ();
                    var label = dir.substring (0, 1).up () + dir.substring (1).replace ("_", "!_");
                    systems += System () { name = label, filesystem_uuid = filesystem_uuid, loader = "/" + relative };
                    break;
                }
            }
        }

        return systems;
    }

    /* The content of GRUB's custom.cfg, which also keeps the menu up long enough to pick from it */
    public string menu_config (System[] systems) {
        var config = new StringBuilder ("# Written by the Oculus Desktop installer\nset timeout_style=menu\nset timeout=5\n");
        foreach (unowned System system in systems) {
            // The UUID comes from the disk, and this is a script run by the boot loader
            if (!Regex.match_simple ("^[A-Fa-f0-9-]+$", system.filesystem_uuid)) {
                continue;
            }

            config.append ("""
menuentry '%s' {
    insmod part_gpt
    insmod fat
    insmod chain
    search --no-floppy --fs-uuid --set=root %s
    chainloader %s
}
""".printf (system.name.replace ("!_", " "), system.filesystem_uuid, system.loader));
        }

        return config.str;
    }
}
