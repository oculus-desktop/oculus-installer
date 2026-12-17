/*-
 * Copyright 2023 elementary, Inc. (https://elementary.io)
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

public class Installer.ConfirmView : AbstractInstallerView {
    construct {
        var image = new Gtk.Image.from_icon_name ("dialog-warning") {
            pixel_size = 128
        };

        title = _("Ready to Install");

        var title_label = new Gtk.Label (title);

        var description_label = new Gtk.Label (_("%s will be installed and set up the first time you start your device.").printf (Utils.get_pretty_name ())) {
            wrap = true,
            xalign = 0
        };
        description_label.add_css_class (Granite.STYLE_CLASS_H3_LABEL);

        var erase_row = new DescriptionRow (
            Configuration.get_default ().mounts == null
                ? _("The selected drive will be erased. Back up anything you want to keep before continuing.")
                : _("The partitions marked to be formatted will be erased. Back up anything you want to keep before continuing."),
            "dialog-warning-symbolic",
            "yellow"
        );

        var updates_row = new DescriptionRow (
            _("%s is downloaded while it installs, so an internet connection is required. After that, system updates come from the same image registry.").printf (Utils.get_pretty_name ()),
            "network-wireless-symbolic",
            "blue"
        );

        var account_row = new DescriptionRow (
            _("You will create your user account the first time you start the installed system."),
            "avatar-default-symbolic",
            "slate"
        );

        var message_box = new Gtk.Box (VERTICAL, 32) {
            valign = CENTER,
            vexpand = true
        };
        message_box.append (description_label);
        message_box.append (erase_row);
        message_box.append (updates_row);
        message_box.append (account_row);

        title_area.append (image);
        title_area.append (title_label);

        content_area.append (message_box);

        var back_button = new Gtk.Button.with_label (_("Back")) {
            action_name = "win.back"
        };

        var next_button = new Gtk.Button.with_label (
            /* A custom layout may keep other systems */
            Configuration.get_default ().mounts == null ? _("Erase and Install") : _("Install")
        );
        next_button.add_css_class (Granite.CssClass.DESTRUCTIVE);
        next_button.clicked.connect (() => next_step ());

        action_box_end.append (back_button);
        action_box_end.append (next_button);
    }
}
