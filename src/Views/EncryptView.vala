/*
 * Copyright 2018–2021 elementary, Inc. (https://elementary.io)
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

public class EncryptView : AbstractInstallerView {
    private ErrorRevealer confirm_entry_revealer;
    private ErrorRevealer pw_error_revealer;
    private Gtk.Button next_button;
    private Gtk.Button encrypt_button;
    private Granite.ValidatedEntry confirm_entry;
    private ValidatedEntry pw_entry;
    private Gtk.CheckButton tpm_check;
    private Gtk.LevelBar pw_levelbar;

    private const string SKIP_STRING = _("Don’t Encrypt");

    private uint announce_timeout_id;

    // A custom layout without a separate /boot can't be encrypted
    public bool can_encrypt { get; construct; }

    public EncryptView (bool can_encrypt = true) {
        Object (cancellable: true, can_encrypt: can_encrypt);
    }

    construct {
        var image = new Gtk.Image.from_icon_name ("drive-harddisk") {
            pixel_size = 128
        };

        var overlay_image = new Gtk.Image.from_icon_name ("security-high") {
            pixel_size = 64,
            halign = Gtk.Align.END,
            valign = Gtk.Align.END
        };

        var overlay = new Gtk.Overlay () {
            child = image,
            halign = CENTER,
            width_request = 60
        };
        overlay.add_overlay (overlay_image);

        title = _("Enable Drive Encryption");

        var title_label = new Gtk.Label (title);

        var protect_row = new DescriptionRow (
            _("Data will only be protected from others with physical access to this device when it is shut down."),
            "security-high-symbolic",
            "green"
        );

        var restart_row = new DescriptionRow (
            _("The encryption password will be required each time this device is turned on. If you forget it, <b>you will not be able to recover data.</b>"),
            "system-reboot-symbolic",
            "blue"
        );

        var keyboard_row = new DescriptionRow (
            _("A built-in or USB keyboard will be required to type the encryption password each time this device is turned on."),
            "input-keyboard-symbolic",
            "slate"
        );

        var message_box = new Gtk.ListBox () {
            selection_mode = BROWSE
        };
        message_box.add_css_class (Granite.STYLE_CLASS_RICH_LIST);
        message_box.add_css_class (Granite.STYLE_CLASS_BACKGROUND);
        message_box.append (protect_row);
        message_box.append (restart_row);
        message_box.append (keyboard_row);

        pw_error_revealer = new ErrorRevealer (".");
        pw_error_revealer.label_widget.add_css_class (Granite.CssClass.WARNING);

        pw_entry = new ValidatedEntry ();

        var pw_label = new Granite.HeaderLabel (_("Encryption Password")) {
            mnemonic_widget = pw_entry,
            secondary_text = _("A unique password for this device, not the password for your user account.")
        };

        pw_levelbar = new Gtk.LevelBar.for_interval (0.0, 100.0);
        pw_levelbar.set_mode (Gtk.LevelBarMode.CONTINUOUS);
        pw_levelbar.add_offset_value ("low", 50.0);
        pw_levelbar.add_offset_value ("high", 75.0);
        pw_levelbar.add_offset_value ("middle", 75.0);

        confirm_entry = new Granite.ValidatedEntry () {
            sensitive = false,
            visibility = false
        };
        confirm_entry.update_property (Gtk.AccessibleProperty.REQUIRED, true, -1);

        var confirm_label = new Granite.HeaderLabel (_("Confirm Password")) {
            mnemonic_widget = confirm_entry
        };

        confirm_entry_revealer = new ErrorRevealer (".");
        confirm_entry_revealer.label_widget.add_css_class (Granite.CssClass.ERROR);

        var tpm_label = new Gtk.Label (_("Unlock automatically with this computer’s security chip")) {
            wrap = true,
            xalign = 0
        };
        var tpm_description = new Gtk.Label (_("No password is needed at startup. This protects a drive that is taken out or thrown away, but not one stolen along with the whole computer.")) {
            wrap = true,
            xalign = 0
        };
        tpm_description.add_css_class (Granite.CssClass.DIM);
        tpm_description.add_css_class (Granite.CssClass.SMALL);

        var tpm_text = new Gtk.Box (VERTICAL, 3);
        tpm_text.append (tpm_label);
        tpm_text.append (tpm_description);

        tpm_check = new Gtk.CheckButton () {
            child = tpm_text,
            visible = false
        };

        var password_box = new Gtk.Box (VERTICAL, 6);
        password_box.append (pw_label);
        password_box.append (pw_entry);
        password_box.append (pw_levelbar);
        password_box.append (pw_error_revealer);
        password_box.append (confirm_label);
        password_box.append (confirm_entry);
        password_box.append (confirm_entry_revealer);

        title_area.append (overlay);
        title_area.append (title_label);

        content_area.valign = CENTER;
        content_area.append (message_box);
        content_area.append (tpm_check);
        content_area.append (password_box);

        encrypt_button = new Gtk.Button.with_label (_("Set Encryption Password")) {
            sensitive = false,
            receives_default = true
        };

        next_button = new Gtk.Button.with_label (_(SKIP_STRING));

        // Encrypting is the suggested choice, unless this layout can't be encrypted
        if (can_encrypt) {
            encrypt_button.add_css_class (Granite.CssClass.SUGGESTED);
        } else {
            next_button.add_css_class (Granite.CssClass.SUGGESTED);
        }

        action_box_end.append (next_button);
        action_box_end.append (encrypt_button);

        shown.connect (() => {
            ((Gtk.Window) get_root ()).default_widget = encrypt_button;
        });

        encrypt_button.clicked.connect (() => {
            unowned var configuration = Configuration.get_default ();
            configuration.tpm_unlock = tpm_check.active;
            configuration.encryption_password = tpm_check.active ? null : pw_entry.text;
            next_step ();
        });

        next_button.clicked.connect (() => {
            // Also when coming back after choosing to encrypt
            unowned var configuration = Configuration.get_default ();
            configuration.tpm_unlock = false;
            configuration.encryption_password = null;
            next_step ();
        });

        tpm_check.toggled.connect (() => {
            password_box.visible = !tpm_check.active;
            // These rows are about the password, and the first would overstate what the security chip protects
            message_box.visible = !tpm_check.active;
            encrypt_button.label = tpm_check.active ? _("Encrypt Drive") : _("Set Encryption Password");
            update_next_button ();
        });

        if (can_encrypt) {
            offer_tpm_unlock.begin ();
        } else {
            message_box.visible = false;
            password_box.visible = false;
            encrypt_button.visible = false;
            content_area.prepend (new DescriptionRow (
                _("To encrypt the drive, go back and also set up a separate /boot partition."),
                "dialog-information-symbolic",
                "blue"
            ));
        }

        pw_entry.changed.connect (() => {
            pw_entry.is_valid = check_password ();
            confirm_entry.is_valid = confirm_password ();
            update_next_button ();
        });

        confirm_entry.changed.connect (() => {
            confirm_entry.is_valid = confirm_password ();
            update_next_button ();
        });

        // Forward keys so we can type immediate when list is focused
        var key_controller = new Gtk.EventControllerKey ();
        key_controller.key_pressed.connect ((keyval, keycode, state) => {
            if (Gdk.keyval_to_unicode (keyval) != 0) {
                key_controller.forward (pw_entry.get_delegate ());
                pw_entry.grab_focus ();
                pw_entry.select_region (-1, -1);
                return Gdk.EVENT_STOP;
            }

            return Gdk.EVENT_PROPAGATE;
        });

        message_box.add_controller (key_controller);
    }

    private async void offer_tpm_unlock () {
        try {
            tpm_check.visible = yield Installer.Daemon.get_default ().get_tpm_unlock_available ();
            // The default where it works, unless a password is already being typed
            tpm_check.active = tpm_check.visible && pw_entry.text == "";
        } catch (GLib.Error e) {
            debug ("Unlocking with the security chip is not offered: %s", e.message);
        }
    }

    private bool check_password () {
        if (pw_entry.text == "") {
            confirm_entry.text = "";
            confirm_entry.sensitive = false;

            pw_levelbar.value = 0;

            pw_entry.set_icon_from_icon_name (Gtk.EntryIconPosition.SECONDARY, null);
            pw_error_revealer.reveal_child = false;
        } else {
            confirm_entry.sensitive = true;

            var pwquality = new PasswordQuality.Settings ();
            void* error;
            var quality = pwquality.check (pw_entry.text, null, null, out error);

            if (quality >= 0) {
                pw_entry.set_icon_from_icon_name (Gtk.EntryIconPosition.SECONDARY, "process-completed-symbolic");
                pw_error_revealer.reveal_child = false;

                pw_levelbar.value = quality;

                if (quality <= 50) {
                    queue_announce (pw_entry, _("Acceptable password"));
                } else if (quality <= 75) {
                    queue_announce (pw_entry, _("Good password"));
                } else {
                    queue_announce (pw_entry, _("Great password"));
                }
            } else {
                pw_entry.set_icon_from_icon_name (Gtk.EntryIconPosition.SECONDARY, "dialog-warning-symbolic");

                pw_error_revealer.reveal_child = true;
                pw_error_revealer.label = ((PasswordQuality.Error) quality).to_string (error);

                pw_levelbar.value = 0;

                queue_announce (pw_entry, pw_error_revealer.label);
            }
            return true;
        }

        return false;
    }

    private bool confirm_password () {
        if (confirm_entry.text != "") {
            if (pw_entry.text != confirm_entry.text) {
                confirm_entry_revealer.label = _("Passwords do not match");
                confirm_entry_revealer.reveal_child = true;

                queue_announce (confirm_entry, confirm_entry_revealer.label);
            } else {
                confirm_entry_revealer.reveal_child = false;
                queue_announce (confirm_entry, _("Passwords match"));
                return true;
            }
        } else {
            confirm_entry_revealer.reveal_child = false;
        }

        return false;
    }

    private void queue_announce (Gtk.Entry entry, string announcement) {
        if (announce_timeout_id != 0) {
            Source.remove (announce_timeout_id);
            announce_timeout_id = 0;
        }

        announce_timeout_id = Timeout.add (500, () => {
            entry.announce (announcement, MEDIUM);
            announce_timeout_id = 0;
            return GLib.Source.REMOVE;
        });
    }

    private void update_next_button () {
        encrypt_button.sensitive = tpm_check.active || (pw_entry.is_valid && confirm_entry.is_valid);
    }

    private class ValidatedEntry : Gtk.Entry {
        public bool is_valid { get; set; default = false; }

        construct {
            activates_default = true;
            visibility = false;
        }
    }

    private class ErrorRevealer : Gtk.Box {
        public bool reveal_child { get; set; }
        public Gtk.Label label_widget { get; private set; }
        public string label { get; construct set; }

        public ErrorRevealer (string label) {
            Object (label: label);
        }

        construct {
            label_widget = new Gtk.Label (label) {
                hexpand = true,
                justify = RIGHT,
                use_markup = true,
                wrap = true,
                xalign = 1
            };
            label_widget.add_css_class (Granite.CssClass.SMALL);

            var revealer = new Gtk.Revealer () {
                child = label_widget,
                transition_type = CROSSFADE
            };

            append (revealer);

            bind_property ("reveal-child", revealer, "reveal-child");
            bind_property ("label", label_widget, "label");
        }
    }
}
