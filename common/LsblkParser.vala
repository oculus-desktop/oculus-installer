/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/**
 * Turns `lsblk --json` output into the structures the installer GUI understands.
 * Kept free of any I/O so it can be unit tested against fixtures.
 */
namespace InstallerDaemon.Lsblk {
    public const string COLUMNS = "NAME,PATH,TYPE,SIZE,RM,RO,ROTA,TRAN,PARTLABEL,MODEL,SERIAL,LOG-SEC,FSTYPE,FSUSED,MOUNTPOINTS,START";

    private bool member_is_set (Json.Object obj, string name) {
        return obj.has_member (name) && !obj.get_null_member (name);
    }

    private string member_string (Json.Object obj, string name) {
        if (!member_is_set (obj, name)) {
            return "";
        }

        var node = obj.get_member (name);
        if (node.get_node_type () != Json.NodeType.VALUE) {
            return "";
        }

        if (node.get_value_type () == typeof (string)) {
            return node.get_string ().strip ();
        }

        return node.get_int ().to_string ();
    }

    private uint64 member_u64 (Json.Object obj, string name, uint64 fallback = 0) {
        if (!member_is_set (obj, name)) {
            return fallback;
        }

        var node = obj.get_member (name);
        if (node.get_node_type () != Json.NodeType.VALUE) {
            return fallback;
        }

        if (node.get_value_type () == typeof (string)) {
            return uint64.parse (node.get_string ());
        }

        return (uint64) node.get_int ();
    }

    private bool member_bool (Json.Object obj, string name) {
        if (!member_is_set (obj, name)) {
            return false;
        }

        var node = obj.get_member (name);
        if (node.get_node_type () != Json.NodeType.VALUE) {
            return false;
        }

        var type = node.get_value_type ();
        if (type == typeof (bool)) {
            return node.get_boolean ();
        }

        if (type == typeof (string)) {
            unowned string value = node.get_string ();
            return value == "1" || value == "true";
        }

        return node.get_int () != 0;
    }

    private bool is_busy_mount (string mount_point) {
        return mount_point == "/"
            || mount_point == "/sysroot"
            || mount_point == "/cdrom"
            || mount_point.has_prefix ("/run/install")
            || mount_point.has_prefix ("/run/initramfs");
    }

    /**
     * Whether the device or anything stacked on top of it (partitions, LUKS, LVM)
     * holds the running system or the live medium.
     */
    private bool contains_busy_mount (Json.Object obj) {
        if (member_is_set (obj, "mountpoints")) {
            var mounts = obj.get_array_member ("mountpoints");
            foreach (unowned var element in mounts.get_elements ()) {
                if (element.get_node_type () == Json.NodeType.VALUE && is_busy_mount (element.get_string ())) {
                    return true;
                }
            }
        }

        if (is_busy_mount (member_string (obj, "mountpoint"))) {
            return true;
        }

        if (member_is_set (obj, "children")) {
            foreach (unowned var child in obj.get_array_member ("children").get_elements ()) {
                if (child.get_node_type () == Json.NodeType.OBJECT && contains_busy_mount (child.get_object ())) {
                    return true;
                }
            }
        }

        return false;
    }

    public bool is_eligible_disk (Json.Object disk) {
        if (member_string (disk, "type") != "disk") {
            return false;
        }

        string name = member_string (disk, "name");
        if (name.has_prefix ("zram") || name.has_prefix ("ram") || name.has_prefix ("loop")
            || name.has_prefix ("sr") || name.has_prefix ("fd") || name.has_prefix ("nbd")) {
            return false;
        }

        if (member_bool (disk, "ro")) {
            return false;
        }

        return !contains_busy_mount (disk);
    }

    public InstallerDaemon.FileSystem to_filesystem (string fstype) {
        switch (fstype) {
            case "btrfs": return InstallerDaemon.FileSystem.BTRFS;
            case "ext2": return InstallerDaemon.FileSystem.EXT2;
            case "ext3": return InstallerDaemon.FileSystem.EXT3;
            case "ext4": return InstallerDaemon.FileSystem.EXT4;
            case "f2fs": return InstallerDaemon.FileSystem.F2FS;
            case "vfat": return InstallerDaemon.FileSystem.FAT32;
            case "ntfs": return InstallerDaemon.FileSystem.NTFS;
            case "swap": return InstallerDaemon.FileSystem.SWAP;
            case "xfs": return InstallerDaemon.FileSystem.XFS;
            case "LVM2_member": return InstallerDaemon.FileSystem.LVM;
            case "crypto_LUKS": return InstallerDaemon.FileSystem.LUKS;
            default: return InstallerDaemon.FileSystem.NONE;
        }
    }

    private InstallerDaemon.Partition to_partition (Json.Object part, uint64 sector_size) {
        uint64 start = member_u64 (part, "start");
        uint64 sectors = member_u64 (part, "size") / sector_size;

        var usage = InstallerDaemon.PartitionUsage ();
        if (member_is_set (part, "fsused")) {
            usage.tag = 1;
            usage.value = member_u64 (part, "fsused") / sector_size;
        }

        return InstallerDaemon.Partition () {
            device_path = member_string (part, "path"),
            filesystem = to_filesystem (member_string (part, "fstype")),
            start_sector = start,
            end_sector = sectors > 0 ? start + sectors - 1 : start,
            sectors_used = usage,
            current_lvm_volume_group = "",
            os_id = "",
            os_name = "",
            os_id_like = "",
            part_name = member_string (part, "partlabel")
        };
    }

    private InstallerDaemon.Disk to_disk (Json.Object disk, bool get_partitions) {
        uint64 sector_size = member_u64 (disk, "log-sec", 512);
        if (sector_size == 0) {
            sector_size = 512;
        }

        string name = member_string (disk, "model");
        if (name == "") {
            name = member_string (disk, "serial").replace ("_", " ");
        }

        if (name == "") {
            name = member_string (disk, "name");
        }

        InstallerDaemon.Partition[] partitions = {};
        if (get_partitions && member_is_set (disk, "children")) {
            foreach (unowned var child in disk.get_array_member ("children").get_elements ()) {
                if (child.get_node_type () != Json.NodeType.OBJECT) {
                    continue;
                }

                var part = child.get_object ();
                if (member_string (part, "type") == "part") {
                    partitions += to_partition (part, sector_size);
                }
            }
        }

        return InstallerDaemon.Disk () {
            name = name,
            device_path = member_string (disk, "path"),
            sectors = member_u64 (disk, "size") / sector_size,
            sector_size = sector_size,
            rotational = member_bool (disk, "rota"),
            removable = member_bool (disk, "rm"),
            transport = member_string (disk, "tran"),
            partitions = partitions
        };
    }

    public InstallerDaemon.DiskInfo parse (string json, bool get_partitions) throws GLib.Error {
        var parser = new Json.Parser ();
        parser.load_from_data (json);

        var root = parser.get_root ();
        if (root == null || root.get_node_type () != Json.NodeType.OBJECT
            || !root.get_object ().has_member ("blockdevices")) {
            throw new GLib.IOError.INVALID_DATA ("lsblk output has no blockdevices");
        }

        InstallerDaemon.Disk[] physical_disks = {};
        foreach (unowned var element in root.get_object ().get_array_member ("blockdevices").get_elements ()) {
            if (element.get_node_type () == Json.NodeType.OBJECT && is_eligible_disk (element.get_object ())) {
                physical_disks += to_disk (element.get_object (), get_partitions);
            }
        }

        return InstallerDaemon.DiskInfo () {
            physical_disks = physical_disks,
            logical_disks = {}
        };
    }

    /**
     * lsblk output of a live session: the ISO medium (sda), the blank target (sdb), the running
     * system's disk (nvme0n1, LUKS + root) and non-installable devices.
     */
    public const string FIXTURE = """{
  "blockdevices": [
    {"name":"sda","path":"/dev/sda","type":"disk","size":3221225472,"rm":true,"ro":false,"rota":false,"model":"Live Medium","serial":"LIVE","log-sec":512,"fstype":null,"fsused":null,"mountpoints":[null],"start":null,
      "children":[{"name":"sda1","path":"/dev/sda1","type":"part","size":3221225472,"rm":true,"ro":false,"rota":false,"model":null,"serial":null,"log-sec":512,"fstype":"iso9660","fsused":null,"mountpoints":["/run/initramfs/live"],"start":2048}]},
    {"name":"sdb","path":"/dev/sdb","type":"disk","size":34359738368,"rm":false,"ro":false,"rota":true,"model":"Blank Disk","serial":"BLANK","log-sec":512,"fstype":null,"fsused":null,"mountpoints":[null],"start":null,
      "children":[
        {"name":"sdb1","path":"/dev/sdb1","type":"part","size":536870912,"rm":false,"ro":false,"rota":true,"model":null,"serial":null,"log-sec":512,"fstype":"vfat","fsused":"1048576","mountpoints":[null],"start":2048},
        {"name":"sdb2","path":"/dev/sdb2","type":"part","size":33000000000,"rm":false,"ro":false,"rota":true,"model":null,"serial":null,"log-sec":512,"fstype":"crypto_LUKS","fsused":null,"mountpoints":[null],"start":1050624}]},
    {"name":"nvme0n1","path":"/dev/nvme0n1","type":"disk","size":512110190592,"rm":false,"ro":false,"rota":false,"model":"Running System","serial":"ROOT","log-sec":512,"fstype":null,"fsused":null,"mountpoints":[null],"start":null,
      "children":[{"name":"nvme0n1p1","path":"/dev/nvme0n1p1","type":"part","size":512110190592,"rm":false,"ro":false,"rota":false,"model":null,"serial":null,"log-sec":512,"fstype":"crypto_LUKS","fsused":null,"mountpoints":[null],"start":2048,
        "children":[{"name":"luks-root","path":"/dev/mapper/luks-root","type":"crypt","size":512000000000,"rm":false,"ro":false,"rota":false,"model":null,"serial":null,"log-sec":512,"fstype":"btrfs","fsused":null,"mountpoints":["/"],"start":null}]}]},
    {"name":"loop0","path":"/dev/loop0","type":"loop","size":1073741824,"rm":false,"ro":true,"rota":false,"model":null,"serial":null,"log-sec":512,"fstype":"squashfs","fsused":null,"mountpoints":[null],"start":null},
    {"name":"zram0","path":"/dev/zram0","type":"disk","size":4294967296,"rm":false,"ro":false,"rota":false,"model":null,"serial":null,"log-sec":4096,"fstype":"swap","fsused":null,"mountpoints":["[SWAP]"],"start":null}
  ]
}""";

    /**
     * Headless self test used by `com.oculusdesktop.installer --self-test` and the unit tests.
     * Returns an error message, or null when everything is fine.
     */
    public string? self_test () {
        try {
            var info = parse (FIXTURE, true);
            if (info.physical_disks.length != 1) {
                return "expected exactly one installable disk, got %d".printf (info.physical_disks.length);
            }

            var disk = info.physical_disks[0];
            if (disk.device_path != "/dev/sdb" || disk.name != "Blank Disk") {
                return "wrong disk selected: %s (%s)".printf (disk.device_path, disk.name);
            }

            if (disk.sectors != 34359738368 / 512 || !disk.rotational || disk.removable) {
                return "wrong disk geometry or flags";
            }

            if (disk.partitions.length != 2) {
                return "expected 2 partitions, got %d".printf (disk.partitions.length);
            }

            if (disk.partitions[0].filesystem != InstallerDaemon.FileSystem.FAT32
                || disk.partitions[0].start_sector != 2048
                || disk.partitions[0].sectors_used.tag != 1) {
                return "wrong ESP partition parsing";
            }

            if (disk.partitions[1].filesystem != InstallerDaemon.FileSystem.LUKS) {
                return "wrong LUKS partition parsing";
            }

            var without_partitions = parse (FIXTURE, false);
            if (without_partitions.physical_disks[0].partitions.length != 0) {
                return "partitions returned when not requested";
            }
        } catch (GLib.Error e) {
            return e.message;
        }

        return null;
    }
}
