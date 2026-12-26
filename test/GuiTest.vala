/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* The wizard, clicked through against the daemon with its fake disks */
namespace InstallerTests {
    [DBus (name = "org.freedesktop.Notifications")]
    public class FakeNotifications : Object {
        public signal void notification_closed (uint32 id, uint32 reason);
        public signal void action_invoked (uint32 id, string action_key);
        public int count = 0;
        public string first = "";
        public int closed = 0;

        public uint32 notify (string app_name, uint32 replaces_id, string app_icon, string summary, string body,
                              string[] actions, HashTable<string, Variant> hints, int32 expire_timeout) throws Error {
            if (count++ == 0) {
                first = summary;
            }
            return count;
        }

        public void close_notification (uint32 id) throws Error {
            closed++;
        }

        public string[] get_capabilities () throws Error {
            return { "body" };
        }
    }

    private FakeNotifications notifications;

    private void all (Gtk.Widget widget, Type type, GenericArray<Gtk.Widget> found) {
        if (widget.get_type ().is_a (type)) {
            found.add (widget);
        }
        for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
            all (child, type, found);
        }
    }

    private Gtk.Widget[] widgets (Gtk.Widget widget, Type type) {
        var found = new GenericArray<Gtk.Widget> ();
        all (widget, type, found);
        var result = new Gtk.Widget[found.length];
        for (int i = 0; i < result.length; i++) {
            result[i] = found[i];
        }
        return result;
    }

    /* Everything the widget says */
    private string text_of (Gtk.Widget widget) {
        var text = new StringBuilder ();
        foreach (unowned var label in widgets (widget, typeof (Gtk.Label))) {
            text.append (((Gtk.Label) label).label);
            text.append ("\n");
        }
        return text.str;
    }

    private Gtk.Button? button (Gtk.Widget widget, string label) {
        foreach (unowned var found in widgets (widget, typeof (Gtk.Button))) {
            if (((Gtk.Button) found).label == label) {
                return (Gtk.Button) found;
            }
        }
        return null;
    }

    private void click (Gtk.Widget widget, string label) {
        var found = button (widget, label);
        if (found == null) {
            error ("No button \"%s\" in:\n%s", label, text_of (widget));
        }
        assert_true (found.sensitive);
        found.clicked ();
    }

    private Gtk.CheckButton choice (Gtk.Widget widget, string text) {
        foreach (unowned var found in widgets (widget, typeof (Gtk.CheckButton))) {
            if (text in text_of (found) || ((Gtk.CheckButton) found).label == text) {
                return (Gtk.CheckButton) found;
            }
        }
        error ("No choice \"%s\"", text);
    }

    private Gtk.ListBoxRow row (Gtk.ListBox list, string text) {
        for (var i = 0; list.get_row_at_index (i) != null; i++) {
            if (text_of (list.get_row_at_index (i)).has_prefix (text)) {
                return list.get_row_at_index (i);
            }
        }
        error ("No row \"%s\"", text);
    }

    private Installer.MainWindow open_window () {
        var window = new Installer.MainWindow () { default_width = 900, default_height = 700 };
        window.present ();
        return window;
    }

    private Adw.NavigationPage page (Installer.MainWindow window) {
        return ((Adw.NavigationView) window.child).visible_page;
    }

    private Adw.NavigationPage wait_page (Installer.MainWindow window, Type type) {
        wait_until (() => page (window).get_type ().is_a (type), type.name ());
        // Let the transition to it end, as it would have before anybody could press something on it
        run_for (600);
        return page (window);
    }

    /* From the language to the choice between trying and installing */
    private Adw.NavigationPage choose_language_and_keyboard (Installer.MainWindow window) {
        var language = page (window);
        var variants = (VariantWidget) widgets (language, typeof (VariantWidget))[0];
        variants.main_listbox.select_row (row (variants.main_listbox, "German"));
        click (language, "Select");
        // German is spoken in several countries: one has to be chosen
        assert_true (page (window) == language);
        assert_nonnull (variants.variant_listbox.get_selected_row ());
        variants.variant_listbox.select_row (variants.variant_listbox.get_row_at_index (0));
        click (language, "Select");

        assert_true (Configuration.get_default ().lang == "de");
        assert_nonnull (Configuration.get_default ().country);

        var keyboard = wait_page (window, typeof (KeyboardLayoutView));
        var layouts = (VariantWidget) widgets (keyboard, typeof (VariantWidget))[0];
        run_for (200);
        layouts.main_listbox.select_row (row (layouts.main_listbox, "German"));
        // It has variants: choosing it shows them first
        click (keyboard, "Select");
        assert_true (page (window) == keyboard);
        var test_mode = Installer.App.test_mode;
        Installer.App.test_mode = false;
        layouts.variant_listbox.select_row (layouts.variant_listbox.get_row_at_index (1));
        Installer.App.test_mode = test_mode;
        assert_true (Configuration.get_default ().keyboard_layout == "de");
        assert_nonnull (Configuration.get_default ().keyboard_variant);
        var sources = new Settings ("org.gnome.desktop.input-sources").get_value ("sources").print (false);
        assert_true ("'de+" in sources);

        click (keyboard, "Select");
        return wait_page (window, typeof (Installer.TryInstallView));
    }

    private void choose_drive (Installer.MainWindow window) {
        var disks = wait_page (window, typeof (Installer.DiskView));
        wait_until (() => widgets (disks, typeof (Installer.DiskButton)).length == 3, "the drives");
        var buttons = widgets (disks, typeof (Installer.DiskButton));
        var drive = (Installer.DiskButton) buttons[0];
        assert_cmpstr (drive.icon_name, CompareOperator.EQ, "oculus-drive-nvme");
        assert_cmpstr (((Installer.DiskButton) buttons[1]).icon_name, CompareOperator.EQ, "drive-removable-media-usb");
        // Too small to install to: listed last and not choosable
        assert_cmpstr (((Installer.DiskButton) buttons[2]).icon_name, CompareOperator.EQ, "media-flash");
        assert_false (buttons[2].sensitive);
        drive.active = true;
        assert_cmpstr (Configuration.get_default ().disk, CompareOperator.EQ, "/dev/oculustest0");
        click (disks, "Next");
    }

    private void secure_boot_on () {
        try {
            FileUtils.set_data (path_in ("secureboot"), { 6, 0, 0, 0, 1 });
        } catch (FileError e) {
            error (e.message);
        }
    }

    private void test_install_on_a_whole_drive () {
        secure_boot_on ();
        Installer.App.test_mode = true;
        var window = open_window ();
        // Offered in other languages in turn, and to screen readers after a while
        Gtk.Stack? titles = null;
        foreach (unowned var found in widgets (page (window), typeof (Gtk.Stack))) {
            if (((Gtk.Stack) found).visible_child is Gtk.Label) {
                titles = (Gtk.Stack) found;
            }
        }
        var first_title = titles.visible_child;
        wait_until (() => titles.visible_child != first_title, "the next language");
        wait_until (() => "espeak Screen reader can be turned on" in calls (), "the spoken hint");

        var choose = choose_language_and_keyboard (window);
        var next = button (choose, "Next");
        assert_false (next.sensitive);
        choice (choose, "Custom Install").active = true;
        assert_cmpstr (next.label, CompareOperator.EQ, "Custom Install");
        choice (choose, "Erase Disk and Install").active = true;
        next.clicked ();

        var check = wait_page (window, typeof (Installer.CheckView));
        assert_true ("Virtual Machine" in text_of (check));
        assert_true ("Your Device May Be Too Slow" in text_of (check));
        click (check, "Install Anyway");
        choose_drive (window);

        var encrypt = wait_page (window, typeof (EncryptView));
        var tpm = (Gtk.CheckButton) widgets (encrypt, typeof (Gtk.CheckButton))[0];
        wait_until (() => tpm.active, "the security chip to be offered");
        assert_nonnull (button (encrypt, "Encrypt Drive"));

        tpm.active = false;
        var set = button (encrypt, "Set Encryption Password");
        assert_false (set.sensitive);
        var entries = widgets (encrypt, typeof (Gtk.Entry));
        var password = (Gtk.Entry) entries[0];
        var confirm = (Gtk.Entry) entries[1];
        assert_false (confirm.sensitive);
        password.text = "abc";
        assert_true (confirm.sensitive);
        run_for (600);
        password.text = "Tr0ub4dor&3-horse-Staple!";
        confirm.text = "something else";
        assert_false (set.sensitive);
        assert_true ("Passwords do not match" in text_of (encrypt));
        run_for (600);
        confirm.text = password.text;
        assert_true (set.sensitive);
        set.clicked ();
        assert_cmpstr (Configuration.get_default ().encryption_password, CompareOperator.EQ, "Tr0ub4dor&3-horse-Staple!");
        var confirmation = wait_page (window, typeof (Installer.ConfirmView));
        assert_true ("The selected drive will be erased" in text_of (confirmation));
        click (confirmation, "Back");

        // Changed to the security chip
        wait_page (window, typeof (EncryptView));
        tpm.active = true;
        password.text = "";
        assert_false (confirm.sensitive);
        click (encrypt, "Encrypt Drive");
        assert_true (Configuration.get_default ().tpm_unlock);
        assert_null (Configuration.get_default ().encryption_password);

        confirmation = wait_page (window, typeof (Installer.ConfirmView));
        reset_machine ();
        secure_boot_on ();
        Installer.App.test_mode = false;
        click (confirmation, "Erase and Install");

        var key = wait_page (window, typeof (RecoveryKeyView));
        assert_true ("sgdisk --zap-all /dev/oculustest0" in calls ());
        assert_true ("20. word" in text_of (key));
        var proceed = button (key, "Continue");
        assert_false (proceed.sensitive);
        choice (key, "I have saved the recovery key").active = true;
        proceed.clicked ();

        var success = wait_page (window, typeof (SuccessView));
        assert_true ("automatically restart in 30 seconds" in text_of (success));
        wait_until (() => "restart in 28 seconds" in text_of (success), "the countdown");
        var reboots = logind.reboots;
        var power_offs = logind.power_offs;
        click (success, "Restart Device");
        click (success, "Shut Down");
        assert_cmpint (logind.reboots, CompareOperator.EQ, reboots + 1);
        assert_cmpint (logind.power_offs, CompareOperator.EQ, power_offs + 1);
    }

    /* Up to the button that starts an install the registry will refuse */
    private Adw.NavigationPage confirm_failing_install (Installer.MainWindow window) {
        var choose = choose_language_and_keyboard (window);
        choice (choose, "Erase Disk and Install").active = true;
        click (choose, "Erase Disk and Install");
        // Warnings dismissed once are not shown again for this window
        click (wait_page (window, typeof (Installer.CheckView)), "Install Anyway");
        choose_drive (window);
        var encrypt = wait_page (window, typeof (EncryptView));
        click (encrypt, "Don’t Encrypt");
        var confirmation = wait_page (window, typeof (Installer.ConfirmView));

        behave ("podman", "echo 'the registry is down'; exit 1");
        Installer.App.test_mode = false;
        return confirmation;
    }

    private void test_retry_at_once () {
        Installer.App.test_mode = true;
        var window = open_window ();
        click (confirm_failing_install (window), "Erase and Install");
        // Pressed while the error page is still sliding in
        wait_until (() => page (window) is ErrorView, "the error");
        click (page (window), "Try Installing Again");
        wait_page (window, typeof (Installer.TryInstallView));
    }

    private void test_failed_install () {
        Installer.App.test_mode = true;
        Utils.desktop_session_path = path_in ("session.desktop");
        put (Utils.desktop_session_path, "x");
        var window = open_window ();
        var confirmation = confirm_failing_install (window);
        click (confirmation, "Erase and Install");
        var progress_log = wait_page (window, typeof (ErrorView));
        var log = (Installer.Terminal) widgets (progress_log, typeof (Installer.Terminal))[0];
        assert_true ("the registry is down" in log.log);
        var details = (Gtk.ToggleButton) widgets (progress_log, typeof (Gtk.ToggleButton))[0];
        details.active = true;
        var revealer = (Gtk.Revealer) widgets (progress_log, typeof (Gtk.Revealer))[0];
        assert_true (revealer.reveal_child);
        details.active = false;
        assert_false (revealer.reveal_child);

        var reboots = logind.reboots;
        click (progress_log, "Restart Device");
        assert_cmpint (logind.reboots, CompareOperator.EQ, reboots + 1);
        session.logout_type = -1;
        click (progress_log, "Try Demo Mode");
        wait_until (() => session.logout_type == 2, "the logout");
        assert_cmpstr (slurp (path_in ("run/demo-mode")), CompareOperator.EQ, "1\n");

        click (progress_log, "Try Installing Again");
        wait_page (window, typeof (Installer.TryInstallView));
    }

    private void test_offline () {
        Installer.App.test_mode = false;
        var window = open_window ();
        Installer.App.test_mode = true;
        var choose = choose_language_and_keyboard (window);
        Installer.App.test_mode = false;
        choice (choose, "Erase Disk and Install").active = true;
        click (choose, "Erase Disk and Install");
        var network = wait_page (window, typeof (Installer.NetworkView));
        // No NetworkManager here: it says so, and does not let the install go on
        wait_until (() => "No Wi-Fi adapter found" in text_of (network), "the network");
        assert_false (button (network, "Continue").sensitive);
        assert_false (button (network, "Connect").sensitive);
        assert_true ("Not connected" in text_of (network));
        click (network, "Cancel Installation");
        wait_page (window, typeof (Installer.TryInstallView));
    }

    private Gtk.Popover menu_of (Gtk.Widget view, string device) {
        foreach (unowned var found in widgets (view, typeof (Installer.PartitionBlock))) {
            var block = (Installer.PartitionBlock) found;
            if (block.partition.device_path == device) {
                return block.menu;
            }
        }
        error ("No partition %s", device);
    }

    private ToggleWidgets partition (Gtk.Widget view, string device) {
        var menu = menu_of (view, device);
        var result = new ToggleWidgets ();
        foreach (unowned var found in widgets (menu, typeof (Granite.SwitchModelButton))) {
            if (result.use == null) {
                result.use = (Granite.SwitchModelButton) found;
            } else {
                result.format = (Granite.SwitchModelButton) found;
            }
        }
        var combos = widgets (menu, typeof (Gtk.ComboBoxText));
        result.use_as = (Gtk.ComboBoxText) combos[0];
        result.type = (Gtk.ComboBoxText) combos[1];
        result.custom = (Gtk.Entry) widgets (menu, typeof (Gtk.Entry))[0];
        result.block = (Installer.PartitionBlock) menu.get_parent ();
        return result;
    }

    private class ToggleWidgets {
        public Granite.SwitchModelButton? use;
        public Granite.SwitchModelButton? format;
        public Gtk.ComboBoxText use_as;
        public Gtk.ComboBoxText type;
        public Gtk.Entry custom;
        public Installer.PartitionBlock block;
    }

    private void test_choosing_partitions () {
        Installer.App.test_mode = true;
        var window = open_window ();
        var choose = choose_language_and_keyboard (window);
        choice (choose, "Custom Install").active = true;
        click (choose, "Custom Install");
        click (wait_page (window, typeof (Installer.CheckView)), "Install Anyway");
        var view = (Installer.PartitioningView) wait_page (window, typeof (Installer.PartitioningView));
        wait_until (() => widgets (view, typeof (Installer.DiskBar)).length > 4, "the example drives");
        var next = button (view, "Next");
        assert_false (next.sensitive);

        // A FAT partition is proposed for starting up
        var efi = partition (view, "/dev/sdc1");
        efi.use.active = true;
        assert_cmpint (efi.use_as.active, CompareOperator.EQ, 2);
        assert_false (efi.type.sensitive);
        assert_false (next.sensitive);

        // Root on NTFS is refused until another file system is chosen
        var root_part = partition (view, "/dev/sda2");
        root_part.use.active = true;
        assert_cmpint (root_part.use_as.active, CompareOperator.EQ, 0);
        root_part.type.active = 5;
        assert_cmpstr (root_part.block.tooltip_text, CompareOperator.EQ, "Invalid file system for root");
        root_part.type.active = 3;
        assert_null (root_part.block.tooltip_text);
        assert_true (root_part.format.active);
        assert_true (next.sensitive);

        // The next one is offered as home, then anything else needs a path
        var home = partition (view, "/dev/sdb1");
        home.use.active = true;
        assert_cmpint (home.use_as.active, CompareOperator.EQ, 1);
        home.type.active = 1;
        assert_cmpstr (home.block.tooltip_text, CompareOperator.EQ, "Invalid file system for home");
        home.use_as.active = 5;
        assert_cmpstr (home.block.tooltip_text, CompareOperator.EQ, "Custom value must begin with /");
        home.custom.text = "/srv";
        assert_null (home.block.tooltip_text);
        home.use_as.active = 3;
        assert_false (home.format.visible);
        assert_true (home.format.active);
        home.use_as.active = 4;
        home.format.active = false;
        home.use.active = false;
        assert_null (home.block.icon);

        // Taking the role of another partition takes it away from that one
        var small = partition (view, "/dev/nvme0n2p1");
        small.use.active = true;
        small.use_as.active = 2;
        assert_false (efi.use.active);
        assert_true (next.sensitive);

        // A tiny partition can't hold the loader
        var tiny = partition (view, "/dev/sda1");
        tiny.use.active = true;
        tiny.use_as.active = 2;
        assert_cmpstr (tiny.block.tooltip_text, CompareOperator.EQ, "EFI partition is too small");
        tiny.type.active = 0;
        assert_cmpstr (tiny.block.tooltip_text, CompareOperator.EQ, "EFI partition has the wrong file system");

        // The Disks page, and back: the choices start over
        click (view, "Modify Partitions…");
        var editor = wait_page (window, typeof (Installer.PartitionEditorView));
        assert_true ("The partition editor could not be loaded" in text_of (editor));
        click (editor, "Done");
        wait_page (window, typeof (Installer.PartitioningView));
        wait_until (() => button (view, "Next").sensitive == false, "the choices to be forgotten");
        wait_until (() => widgets (view, typeof (Installer.DiskBar)).length > 4, "the drives again");
    }

    private const string PROPOSED = """{"blockdevices":[
 {"name":"oculustest0","path":"/dev/oculustest0","type":"disk","size":100000000000,"model":"Test Disk","tran":"sata","rota":true,"log-sec":512,
  "children":[
   {"name":"oculustest0p1","path":"/dev/oculustest0p1","type":"part","size":536870912,"fstype":"vfat","start":2048,"partlabel":"Oculus EFI"},
   {"name":"oculustest0p2","path":"/dev/oculustest0p2","type":"part","size":1073741824,"fstype":"ext4","start":1050624,"partlabel":"Oculus boot"},
   {"name":"oculustest0p3","path":"/dev/oculustest0p3","type":"part","size":40000000000,"fstype":"btrfs","start":3147776,"partlabel":"Oculus root"},
   {"name":"oculustest0p7","path":"/dev/null","type":"part","size":1000000000,"fstype":"crypto_LUKS","start":81272776}
  ]}
]}""";

    private void test_installing_on_chosen_partitions () {
        put (path_in ("disks.json"), PROPOSED);
        // A layout made for installing on the Disks page needs no assigning
        Installer.App.test_mode = false;
        var view = new Installer.PartitioningView ();
        var holder = new Gtk.Window () { child = view };
        holder.present ();
        wait_until (() => button (view, "Next").sensitive, "the proposed layout");
        assert_cmpint (view.mounts.size, CompareOperator.EQ, 3);

        var menu = menu_of (view, "/dev/null");
        var entries = widgets (menu, typeof (Gtk.Entry));
        var password = (Gtk.Entry) entries[0];
        var name = (Gtk.Entry) entries[1];
        var decrypt = button (menu, "Decrypt");
        assert_false (decrypt.sensitive);
        behave ("cryptsetup", "cat > /dev/null; exit 2");
        password.text = "wrong";
        decrypt.clicked ();
        wait_until (() => "cryptsetup open" in calls (), "the attempt");
        run_for (200);
        assert_cmpint (view.luks.size, CompareOperator.EQ, 0);
        reset_machine ();
        put (path_in ("disks.json"), PROPOSED);
        password.text = "right";
        name.activate ();
        wait_until (() => "LUKS volume was decrypted" in text_of (menu), "the decrypted volume");
        assert_cmpint (view.luks.size, CompareOperator.EQ, 1);
        wait_until (() => widgets (view, typeof (Installer.DiskBar)).length == 2, "its file system");
    }

    private void test_custom_install () {
        put (path_in ("disks.json"), PROPOSED);
        Installer.App.test_mode = true;
        var window = open_window ();
        var choose = choose_language_and_keyboard (window);
        choice (choose, "Custom Install").active = true;
        click (choose, "Custom Install");
        Installer.App.test_mode = false;
        var check = wait_page (window, typeof (Installer.CheckView));
        click (check, "Install Anyway");
        var view = wait_page (window, typeof (Installer.PartitioningView));
        wait_until (() => button (view, "Next").sensitive, "the proposed layout");
        click (view, "Next");
        // With a separate /boot the root can be encrypted
        var encrypt = wait_page (window, typeof (EncryptView));
        click (encrypt, "Don’t Encrypt");
        var confirmation = wait_page (window, typeof (Installer.ConfirmView));
        assert_true ("marked to be formatted" in text_of (confirmation));
        click (confirmation, "Install");
        wait_page (window, typeof (SuccessView));
        assert_true ("mkfs.btrfs --force --label oculus-root /dev/oculustest0p3" in calls ());
        assert_false ("sgdisk" in calls ());
    }

    private void test_without_boot_partition () {
        Installer.App.test_mode = true;
        var view = new EncryptView (false);
        var window = new Gtk.Window () { child = view };
        window.present ();
        assert_true ("set up a separate /boot partition" in text_of (view));
        assert_false (button (view, "Set Encryption Password").visible);
        window.destroy ();

        // The progress page on its own, and its log
        var progress = new ProgressView ();
        var holder = new Gtk.Window () { child = progress };
        holder.present ();
        var toggle = (Gtk.ToggleButton) widgets (progress, typeof (Gtk.ToggleButton))[0];
        LogHelper.get_default ().log_func (InstallerDaemon.LogLevel.WARN, "careful");
        LogHelper.get_default ().log_func (InstallerDaemon.LogLevel.TRACE, "trace");
        toggle.active = true;
        assert_cmpstr (toggle.tooltip_text, CompareOperator.EQ, "Hide log");
        toggle.active = false;
        assert_cmpstr (toggle.tooltip_text, CompareOperator.EQ, "Show log");
        assert_true ("WARN: careful" in progress.get_log ());
        var bar = (Gtk.ProgressBar) widgets (progress, typeof (Gtk.ProgressBar))[0];
        // The pretend installation of test mode moves the bar without touching anything
        progress.start_installation ();
        wait_until (() => bar.fraction > 0, "the pretend progress");
        assert_true ("Partitioning Drive" in text_of (progress));
        assert_cmpstr (calls (), CompareOperator.EQ, "");
    }

    private void test_names () {
        var hostname = Utils.get_hostname ();
        assert_true (hostname.has_suffix ("-01234567") || hostname == "oculus-desktop");
        assert_cmpstr (LocaleHelper.get_main_country ("de"), CompareOperator.EQ, "DE");
        assert_cmpstr (LocaleHelper.get_main_country ("pt"), CompareOperator.EQ, "PT");
        assert_null (LocaleHelper.get_main_country ("zz"));
        var languages = LocaleHelper.get_lang_entries ();
        assert_true (languages["en"].countries.length > 1);

        bool? found = null;
        LocaleHelper.language2locale.begin ("de_DE", (obj, res) => {
            string? locale;
            found = LocaleHelper.language2locale.end (res, out locale);
        });
        wait_until (() => found != null, "the locale");

        var layout = new Installer.KeyboardLayout ("us", "English (US)");
        assert_false (layout.has_variants ());
        assert_cmpstr (layout.to_gsd_variant ().print (false), CompareOperator.EQ, "[('xkb', 'us')]");
        var russian = new Installer.KeyboardLayout ("ru", "Russian");
        russian.add_variant ("phonetic", "Russian (phonetic)");
        assert_true (russian.has_variants ());
        assert_cmpstr (russian.to_gsd_variant ().print (false), CompareOperator.EQ, "[('xkb', 'us'), ('xkb', 'ru')]");
        var phonetic = (Installer.KeyboardVariant) russian.get_variants ().get_item (1);
        assert_cmpstr (phonetic.to_gsd_variant ().print (false), CompareOperator.EQ, "[('xkb', 'us'), ('xkb', 'ru+phonetic')]");
        var plain = (Installer.KeyboardVariant) russian.get_variants ().get_item (0);
        assert_cmpstr (plain.display_name, CompareOperator.EQ, "Default");
    }

    private void test_shutdown_in_test_mode () {
        Installer.App.test_mode = true;
        var before = logind.power_offs;
        Test.expect_message (null, LogLevelFlags.LEVEL_CRITICAL, "*Test mode shutdown*");
        Utils.shutdown ();
        Test.assert_expected_messages ();
        assert_cmpint (logind.power_offs, CompareOperator.EQ, before);
        Installer.App.test_mode = false;
    }

    private Installer.SplashWindowList splash_and_main (Installer.App app) {
        var list = new Installer.SplashWindowList ();
        foreach (unowned var window in app.get_windows ()) {
            if (window is Installer.Splash.SplashWindow) {
                list.splash = (Installer.Splash.SplashWindow) window;
            } else if (window is Installer.MainWindow) {
                list.main = (Installer.MainWindow) window;
            }
        }
        return list;
    }

    private void test_application () {
        var check = new Installer.App ();
        assert_cmpint (check.run ({ "installer", "--self-test" }), CompareOperator.EQ, 0);
        Installer.App.self_test = false;

        Installer.App.test_mode = false;
        Installer.App.no_splash = false;
        var app = new Installer.App ();
        try {
            app.register ();
        } catch (Error e) {
            error (e.message);
        }
        app.hold ();
        // On battery, so it asks for power
        wait_until (() => notifications.count > 0, "the battery warning");
        assert_cmpstr (notifications.first, CompareOperator.EQ, "Connect to a Power Source");
        // Let the reply with the notification's number arrive, which withdrawing it needs
        run_for (300);
        services.run (() => {
            upower.on_battery = false;
            var changed = new VariantBuilder (VariantType.VARDICT);
            changed.add ("{sv}", "OnBattery", new Variant.boolean (false));
            try {
                services.connection.emit_signal (null, "/org/freedesktop/UPower", "org.freedesktop.DBus.Properties",
                                                 "PropertiesChanged", new Variant ("(sa{sv}as)", "org.freedesktop.UPower", changed, null));
            } catch (Error e) {
                error (e.message);
            }
        });
        wait_until (() => notifications.closed > 0, "the warning to be withdrawn");

        app.activate ();
        var splash = splash_and_main (app).splash;
        assert_nonnull (splash);
        run_for (600);
        var finished = false;
        splash.finished.connect (() => finished = true);
        // The window has key controllers of GTK's own too: none of them ends the animation
        var controllers = splash.observe_controllers ();
        uint[] keyvals = { Gdk.Key.a, Gdk.Key.Escape };
        foreach (var keyval in keyvals) {
            for (uint i = 0; i < controllers.get_n_items (); i++) {
                var keys = controllers.get_item (i) as Gtk.EventControllerKey;
                if (keys != null) {
                    bool taken;
                    Signal.emit_by_name (keys, "key-pressed", keyval, 0, 0, out taken);
                }
            }
            assert_true (finished == (keyval == Gdk.Key.Escape));
        }
        wait_until (() => splash_and_main (app).splash == null && splash_and_main (app).main != null, "the wizard");
        var main = splash_and_main (app).main;
        assert_true (main.visible);
        // Activating again only presents it
        app.activate ();
        assert_cmpint ((int) app.get_windows ().length (), CompareOperator.EQ, 1);
        main.destroy ();

        Installer.App.no_splash = true;
        app.activate ();
        assert_nonnull (splash_and_main (app).main);
        splash_and_main (app).main.destroy ();
        app.release ();
    }

    private void test_splash_without_motion () {
        Gtk.Settings.get_default ().gtk_enable_animations = false;
        var splash = new Installer.Splash.SplashWindow ();
        var finished = false;
        splash.finished.connect (() => finished = true);
        splash.present ();
        wait_until (() => finished, "the still logo to be left");
        splash.fade_out_and_close ();
        splash.fade_out_and_close ();
        run_for (100);
    }

    /* The machine as it was, and a wizard that has not been told anything yet */
    private void set_up_gui (void* fixture) {
        set_up_machine ();
        put (path_in ("run/demo-mode"), "");
        unowned var configuration = Configuration.get_default ();
        configuration.country = null;
        configuration.mounts = null;
        configuration.luks = null;
        configuration.tpm_unlock = false;
        configuration.encryption_password = null;
    }

    /* Closes every window a case opened and puts the application's switches back */
    private void tear_down_gui (void* fixture) {
        var toplevels = Gtk.Window.get_toplevels ();
        var windows = new GenericArray<Gtk.Window> ();
        for (uint i = 0; i < toplevels.get_n_items (); i++) {
            windows.add ((Gtk.Window) toplevels.get_item (i));
        }
        for (uint i = 0; i < windows.length; i++) {
            windows[i].destroy ();
        }
        run_for (50);

        Installer.App.test_mode = false;
        Installer.App.no_splash = false;
        Utils.desktop_session_path = "/nonexistent";
        Gtk.Settings.get_default ().gtk_enable_animations = true;
        tear_down_machine ();
    }

    private void add_gui_tests () {
        Utils.desktop_session_path = "/nonexistent";
        notifications = new FakeNotifications ();
        services.run (() => {
            try {
                services.connection.register_object ("/org/freedesktop/Notifications", notifications);
            } catch (IOError e) {
                error (e.message);
            }
        });
        services.own ("org.freedesktop.Notifications");
        Adw.init ();
        Granite.init ();

        var suite = new TestSuite ("gui");
        // First: the application itself, before any page has been made
        suite.add (new TestCase ("application", set_up_gui, (fixture) => test_application (), tear_down_gui));
        suite.add (new TestCase ("install-on-a-whole-drive", set_up_gui, (fixture) => test_install_on_a_whole_drive (), tear_down_gui));
        suite.add (new TestCase ("retry-at-once", set_up_gui, (fixture) => test_retry_at_once (), tear_down_gui));
        suite.add (new TestCase ("failed-install", set_up_gui, (fixture) => test_failed_install (), tear_down_gui));
        suite.add (new TestCase ("offline", set_up_gui, (fixture) => test_offline (), tear_down_gui));
        suite.add (new TestCase ("choosing-partitions", set_up_gui, (fixture) => test_choosing_partitions (), tear_down_gui));
        suite.add (new TestCase ("proposed-and-encrypted-partitions", set_up_gui, (fixture) => test_installing_on_chosen_partitions (), tear_down_gui));
        suite.add (new TestCase ("install-on-chosen-partitions", set_up_gui, (fixture) => test_custom_install (), tear_down_gui));
        suite.add (new TestCase ("pages-on-their-own", set_up_gui, (fixture) => test_without_boot_partition (), tear_down_gui));
        suite.add (new TestCase ("names", set_up_gui, (fixture) => test_names (), tear_down_gui));
        suite.add (new TestCase ("splash-without-motion", set_up_gui, (fixture) => test_splash_without_motion (), tear_down_gui));
        TestSuite.get_root ().add_suite ((owned) suite);
        Test.add_func ("/gui/shutdown-in-test-mode", test_shutdown_in_test_mode);
    }
}

public class Installer.SplashWindowList {
    public Splash.SplashWindow? splash;
    public MainWindow? main;
}
