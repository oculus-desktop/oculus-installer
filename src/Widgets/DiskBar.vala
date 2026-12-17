/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2018-2024 elementary, Inc. (https://elementary.io)
 *
 * Authored by: Michael Aaron Murphy <michael@system76.com>
 */

public class Installer.DiskBar: Gtk.Box {
    public InstallerDaemon.Disk disk { get; construct; }
    public Gee.ArrayList<PartitionBlock> partitions { get; construct; }

    public DiskBar (InstallerDaemon.Disk disk, Gee.ArrayList<PartitionBlock> partitions) {
        Object (
            disk: disk,
            partitions: partitions
        );
    }

    class construct {
        set_css_name ("levelbar");
    }

    construct {
        var name_label = new Granite.HeaderLabel (disk.name) {
            // Calculate the actual size of the disk in bytes for the label
            secondary_text = "%s %s".printf (disk.device_path, GLib.format_size (disk.sectors * disk.sector_size))
        };

        var bar = new PartitionContainer (disk.sectors, partitions);

        var legend_box = new Gtk.Box (VERTICAL, 6) {
            halign = START
        };

        foreach (PartitionBlock partition_block in partitions) {
            var legend = new Legend (partition_block.partition, disk.sector_size);
            legend_box.append (legend);

            var click_gesture = new Gtk.GestureClick ();
            click_gesture.released.connect (partition_block.menu.popup);

            legend.add_controller (click_gesture);
        }

        uint64 used_sectors = 0;
        foreach (PartitionBlock partition in partitions) {
            used_sectors += partition.get_partition_size_in_sectors ();
        }

        // If more than 1% of the disk is unused, show a legend for the unused space
        if ((double)(disk.sectors - used_sectors) / disk.sectors > 0.01) {
            var legend = new Legend.unused ((disk.sectors - used_sectors) * disk.sector_size);
            legend_box.append (legend);
        }

        orientation = VERTICAL;
        hexpand = true;
        spacing = 12;
        append (name_label );
        append (bar);
        append (legend_box);

        // Lie about orientation for styling reasons
        css_classes = {"horizontal"};
    }

    /*
     * The blocks of a drive side by side, each as wide as its share of the drive. This was a ConstraintLayout,
     * whose solver crashes GTK on some real layouts (a Windows drive, a 4 TB drive with one partition), so the
     * widths are worked out here instead.
     */
    private class PartitionContainer : Gtk.Widget {
        // A block is never narrower than this share of the bar, so a small partition stays visible
        private const double MINIMUM_SHARE = 0.02;
        private const int NATURAL_WIDTH = 600;

        public Gee.ArrayList<PartitionBlock> partitions { get; construct; }
        public uint64 total_disk_sectors { get; construct; }

        private double[] shares = {};

        public PartitionContainer (uint64 total_disk_sectors, Gee.ArrayList<PartitionBlock> partitions) {
            Object (
                total_disk_sectors: total_disk_sectors,
                partitions: partitions
            );
        }

        construct {
            uint64 used_sectors = 0;
            foreach (var partition in partitions) {
                var size = partition.get_partition_size_in_sectors ();
                used_sectors += size;
                append_block (partition, share_of (size));
            }

            // make sure if somehow used_sectors > total_disk_sectors, we clamp it to total_disk_sectors
            used_sectors = uint64.min (used_sectors, total_disk_sectors);

            // If more than 1% of the disk is unused, show a block for the unused space
            var unused_sectors = total_disk_sectors - used_sectors;
            if (total_disk_sectors > 0 && (double) unused_sectors / total_disk_sectors > 0.01) {
                var unused_bar = new Block ();
                unused_bar.add_css_class ("unused");

                append_block (unused_bar, share_of (unused_sectors));
            }
        }

        ~PartitionContainer () {
            while (get_first_child () != null) {
                get_first_child ().unparent ();
            }
        }

        private double share_of (uint64 sectors) {
            if (total_disk_sectors == 0) {
                return MINIMUM_SHARE;
            }

            return double.max ((double) sectors / total_disk_sectors, MINIMUM_SHARE);
        }

        private void append_block (Gtk.Widget widget, double share) {
            widget.set_parent (this);
            shares += share;
        }

        public override Gtk.SizeRequestMode get_request_mode () {
            return HEIGHT_FOR_WIDTH;
        }

        public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural, out int minimum_baseline, out int natural_baseline) {
            minimum_baseline = -1;
            natural_baseline = -1;

            if (orientation == HORIZONTAL) {
                // Fit whatever width the page gives it, down to a sliver per block
                minimum = (int) shares.length * 2;
                natural = int.max (minimum, NATURAL_WIDTH);
                return;
            }

            minimum = 0;
            natural = 0;
            for (var child = get_first_child (); child != null; child = child.get_next_sibling ()) {
                int child_minimum, child_natural;
                child.measure (VERTICAL, -1, out child_minimum, out child_natural, null, null);
                minimum = int.max (minimum, child_minimum);
                natural = int.max (natural, child_natural);
            }
        }

        public override void size_allocate (int width, int height, int baseline) {
            double total = 0;
            foreach (var share in shares) {
                total += share;
            }

            if (total <= 0) {
                return;
            }

            var x = 0;
            var index = 0;
            double running = 0;
            for (var child = get_first_child (); child != null; child = child.get_next_sibling ()) {
                running += shares[index++];

                // Edges follow the running total, so the blocks add up to the full width without gaps
                var end = child.get_next_sibling () == null ? width : (int) Math.round (width * running / total);
                end = int.max (end, x);
                child.allocate_size (Gtk.Allocation () { x = x, y = 0, width = end - x, height = height }, -1);
                x = end;
            }
        }
    }

    private class Legend : Gtk.Grid {
        public string ppath { get; construct; }
        public uint64 size { get; construct; }
        public string fs { get; construct; }
        public string? vg { get; construct; default = null; }

        public Legend (InstallerDaemon.Partition partition, uint64 sector_size) {
            Object (
                ppath: (partition.os_name != null && partition.os_name != "")
                    ? "%s (%s)".printf (partition.os_name, partition.device_path)
                    : partition.device_path,
                // Calculate the actual size of the partition in bytes for the label
                size: (partition.end_sector - partition.start_sector) * sector_size,
                fs: partition.filesystem.to_string (),
                vg: partition.filesystem == LVM ? partition.current_lvm_volume_group : null
            );
        }

        public Legend.unused (uint64 size_in_bytes) {
            Object (
                ppath: "unused",
                size: size_in_bytes,
                fs: "unused"
            );
        }

        construct {
            var fill_round = new Block () {
                valign = CENTER
            };
            fill_round.add_css_class ("legend");
            fill_round.add_css_class (fs);

            var format_size = GLib.format_size (size);

            var info = new Gtk.Label (
                (vg == null)
                    ? _("%s (%s)").printf (format_size, fs)
                    : _("%s (%s: <b>%s</b>)").printf (format_size, fs, vg)
            ) {
                halign = START,
            };
            info.add_css_class (Granite.CssClass.DIM);
            info.add_css_class (Granite.CssClass.SMALL);
            info.use_markup = true;

            var path = new Gtk.Label (ppath) {
                halign = START
            };

            column_spacing = 12;
            attach (fill_round, 0, 0, 1, 2);
            attach (path, 1, 0);
            attach (info, 1, 1);
        }
    }

    private class Block : Gtk.Grid {
        class construct {
            set_css_name ("block");
        }
    }
}
