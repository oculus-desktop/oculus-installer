/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2018-2024 elementary, Inc. (https://elementary.io)
 *
 * Authored by: Michael Aaron Murphy <michael@system76.com>
 */

public class Installer.PartitionBlock : Adw.Bin {
    public Icon? icon { get; set; default = null; }

    private Gtk.Popover _menu;
    public Gtk.Popover menu {
        get {
            return _menu;
        }

        set {
            _menu = value;
            _menu.set_parent (this);
            _menu.position = BOTTOM;

            var click_gesture = new Gtk.GestureClick ();
            click_gesture.released.connect (_menu.popup);

            add_controller (click_gesture);
        }
    }

    public InstallerDaemon.Partition partition { get; construct; }

    public PartitionBlock (InstallerDaemon.Partition partition) {
        Object (partition: partition);
    }

    class construct {
        set_css_name ("block");
    }

    construct {
        var image = new Gtk.Image () {
            halign = END,
            valign = END
        };

        var overlay = new Gtk.Overlay () {
            child = image
        };

        // Logo of the operating system already installed on this partition (from its os-release), if any
        if (partition.os_id != null && partition.os_id != "") {
            overlay.add_overlay (new Gtk.Image.from_icon_name (
                InstallerDaemon.OsRelease.icon_name (partition.os_id, partition.os_id_like ?? "")
            ) {
                halign = START,
                valign = END,
                pixel_size = 24
            });
        }

        child = overlay;
        tooltip_text = (partition.os_name != null && partition.os_name != "")
            ? "%s\n%s".printf (partition.os_name, partition.device_path)
            : partition.device_path;

        add_css_class (partition.filesystem.to_string ());

        bind_property ("icon", image, "gicon", SYNC_CREATE);
    }

    public uint64 get_partition_size_in_sectors () {
        return (partition.end_sector - partition.start_sector) + 1;
    }
}
