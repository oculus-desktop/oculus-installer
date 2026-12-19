/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/**
 * Shows the recovery key of a drive that the TPM unlocks. It is the only other way in, so the installation
 * can't be finished without confirming that it was saved.
 */
public class RecoveryKeyView : AbstractInstallerView {
    public string key { get; construct; }

    public RecoveryKeyView (string key) {
        Object (key: key);
    }

    construct {
        var image = new Gtk.Image.from_icon_name ("security-high") {
            pixel_size = 128
        };

        title = _("Save Your Recovery Key");

        var title_label = new Gtk.Label (title) {
            justify = CENTER,
            wrap = true
        };

        var description_label = new Gtk.Label (_("If this computer’s security chip can’t unlock the drive, for example after a firmware or Secure Boot change, this key is the only way to get your files back. Write it down, in order, or photograph it, and keep it somewhere other than this computer. It won’t be shown again.")) {
            wrap = true,
            xalign = 0
        };

        var key_grid = new Gtk.Grid () {
            column_spacing = 18,
            row_spacing = 4,
            halign = CENTER,
            margin_top = 12,
            margin_end = 12,
            margin_bottom = 12,
            margin_start = 12
        };

        if (key == "") {
            key_grid.attach (new Gtk.Label (_("The recovery key could not be read")), 0, 0);
        } else {
            // Numbered, down four columns, so that it can be copied without losing the place
            var words = key.split (" ");
            var rows = (words.length + 3) / 4;
            for (int i = 0; i < words.length; i++) {
                var word_label = new Gtk.Label ("%d. %s".printf (i + 1, words[i])) { xalign = 0 };
                word_label.add_css_class ("monospace");
                key_grid.attach (word_label, i / rows, i % rows);
            }
        }

        var key_card = new Gtk.Box (VERTICAL, 0);
        key_card.add_css_class (Granite.STYLE_CLASS_CARD);
        key_card.append (key_grid);

        var saved_check = new Gtk.CheckButton.with_label (_("I have saved the recovery key"));

        var content = new Gtk.Box (VERTICAL, 24) {
            valign = CENTER,
            vexpand = true
        };
        content.append (description_label);
        content.append (key_card);
        content.append (saved_check);

        title_area.append (image);
        title_area.append (title_label);

        content_area.append (content);

        var next_button = new Gtk.Button.with_label (_("Continue")) {
            // Without a key there is nothing to save, and no reason to keep the person here
            sensitive = key == ""
        };
        next_button.add_css_class (Granite.CssClass.SUGGESTED);
        next_button.clicked.connect (() => next_step ());

        saved_check.toggled.connect (() => {
            next_button.sensitive = saved_check.active;
        });

        action_box_end.append (next_button);
    }
}
