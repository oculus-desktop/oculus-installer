/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The Disks page of System Settings, hosted here to create and change partitions */
public class Installer.PartitionEditorView : Adw.NavigationPage {
    // A plug keeps one widget for as long as it is loaded
    private static Switchboard.Plug? plug = null;

    construct {
        title = _("Modify Partitions");

        if (plug == null) {
            plug = Switchboard.PlugsManager.load_plug ("hardware/libdisks.so");
        }

        var content = plug != null
            ? plug.get_widget ()
            : new Gtk.Label (_("The partition editor could not be loaded"));
        content.vexpand = true;

        var done_button = new Gtk.Button.with_label (_("Done")) {
            action_name = "win.back",
            halign = END,
            margin_top = 12,
            margin_end = 12,
            margin_bottom = 12,
            margin_start = 12
        };
        done_button.add_css_class (Granite.CssClass.SUGGESTED);

        var box = new Gtk.Box (VERTICAL, 0);
        box.append (content);
        box.append (new Gtk.Separator (HORIZONTAL));
        box.append (done_button);
        child = box;

        if (plug != null) {
            shown.connect (() => plug.shown ());
            hidden.connect (() => {
                plug.hidden ();
                // So that the next visit can put it in its page
                box.remove (content);
            });
        }
    }
}
