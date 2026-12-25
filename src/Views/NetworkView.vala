/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/**
 * Lets the user get online before installing, since Oculus Desktop is downloaded while it installs.
 * Wired connections need no setup (NetworkManager brings them up); this view mainly lists Wi-Fi networks
 * and connects to one through NetworkManager.
 */
public class Installer.NetworkView : AbstractInstallerView {
    private NM.Client? client = null;
    private NM.DeviceWifi? wifi = null;
    private Gtk.ListBox network_list;
    private Gtk.Label status_label;
    private Gtk.Image status_image;
    private Gtk.Label empty_label;
    private Gtk.Revealer password_revealer;
    private Gtk.PasswordEntry password_entry;
    private Gtk.Label error_label;
    private Gtk.Button connect_button;
    private Gtk.Button next_button;
    private Gtk.Spinner spinner;
    private uint scan_timeout_id = 0;
    private bool connecting = false;

    public NetworkView () {
        Object (cancellable: true);
    }

    construct {
        title = _("Connect to the Internet");

        var image = new Gtk.Image.from_icon_name ("network-wireless") {
            pixel_size = 128
        };
        var title_label = new Gtk.Label (title);
        title_area.append (image);
        title_area.append (title_label);

        var explanation = new Gtk.Label (
            _("%s is downloaded while it installs. Connect to a Wi-Fi network, or plug in a network cable.").printf (Utils.get_pretty_name ())
        ) {
            wrap = true,
            xalign = 0
        };

        status_image = new Gtk.Image.from_icon_name ("network-offline-symbolic");
        status_label = new Gtk.Label (_("Not connected")) {
            xalign = 0,
            hexpand = true
        };
        spinner = new Gtk.Spinner ();

        var status_box = new Gtk.Box (HORIZONTAL, 6);
        status_box.append (status_image);
        status_box.append (status_label);
        status_box.append (spinner);

        empty_label = new Gtk.Label (_("Looking for Wi-Fi networks…")) {
            xalign = 0,
            wrap = true
        };
        empty_label.add_css_class (Granite.CssClass.DIM);

        network_list = new Gtk.ListBox () {
            selection_mode = SINGLE
        };
        network_list.add_css_class (Granite.STYLE_CLASS_RICH_LIST);

        var scrolled = new Gtk.ScrolledWindow () {
            child = network_list,
            hscrollbar_policy = NEVER,
            min_content_height = 160,
            vexpand = true
        };
        scrolled.add_css_class (Granite.STYLE_CLASS_CARD);

        password_entry = new Gtk.PasswordEntry () {
            show_peek_icon = true,
            placeholder_text = _("Password"),
            hexpand = true
        };

        error_label = new Gtk.Label ("") {
            xalign = 0,
            wrap = true,
            visible = false
        };
        error_label.add_css_class (Granite.CssClass.ERROR);

        var password_box = new Gtk.Box (VERTICAL, 6);
        password_box.append (password_entry);
        password_box.append (error_label);

        password_revealer = new Gtk.Revealer () {
            child = password_box,
            transition_type = SLIDE_DOWN
        };

        content_area.valign = CENTER;
        content_area.append (explanation);
        content_area.append (status_box);
        content_area.append (empty_label);
        content_area.append (scrolled);
        content_area.append (password_revealer);

        connect_button = new Gtk.Button.with_label (_("Connect")) {
            sensitive = false
        };

        next_button = new Gtk.Button.with_label (_("Continue")) {
            sensitive = false,
            receives_default = true
        };
        next_button.add_css_class (Granite.CssClass.SUGGESTED);

        action_box_end.append (connect_button);
        action_box_end.append (next_button);

        network_list.row_selected.connect (on_row_selected);
        password_entry.changed.connect (update_connect_sensitivity);
        password_entry.activate.connect (() => connect_selected.begin ());
        connect_button.clicked.connect (() => connect_selected.begin ());
        next_button.clicked.connect (() => next_step ());

        setup.begin ();
    }

    ~NetworkView () {
        if (scan_timeout_id != 0) {
            Source.remove (scan_timeout_id);
        }
    }

    private async void setup () {
        try {
            client = yield new NM.Client.async (null);
        } catch (Error e) {
            warning ("Could not reach NetworkManager: %s", e.message);
            empty_label.label = _("Network settings are not available.");
            return;
        }

        client.notify["state"].connect (update_status);
        client.notify["connectivity"].connect (update_status);
        client.device_added.connect (find_wifi_device);
        client.device_removed.connect (find_wifi_device);

        find_wifi_device ();
        update_status ();
    }

    private void find_wifi_device () {
        NM.DeviceWifi? found = null;
        foreach (unowned NM.Device device in client.get_devices ()) {
            if (device is NM.DeviceWifi) {
                found = (NM.DeviceWifi) device;
                break;
            }
        }

        // Without an adapter there is nothing to compare with: still say so, the first time too
        if (found != null && found == wifi) {
            return;
        }

        wifi = found;
        if (wifi == null) {
            empty_label.label = _("No Wi-Fi adapter found. Plug in a network cable instead.");
            rebuild_list ();
            return;
        }

        empty_label.label = _("Looking for Wi-Fi networks…");
        wifi.access_point_added.connect (rebuild_list);
        wifi.access_point_removed.connect (rebuild_list);
        wifi.notify["active-access-point"].connect (update_status);
        scan ();
        scan_timeout_id = Timeout.add_seconds (10, () => {
            scan ();
            return Source.CONTINUE;
        });
        rebuild_list ();
    }

    private void scan () {
        if (wifi == null) {
            return;
        }

        wifi.request_scan_async.begin (null, (obj, res) => {
            try {
                wifi.request_scan_async.end (res);
            } catch (Error e) {
                // Scans are rate limited and refused while connecting; the list still updates
            }
        });
    }

    private void update_status () {
        bool online = client.state == NM.State.CONNECTED_GLOBAL
            || client.state == NM.State.CONNECTED_SITE
            || client.connectivity == NM.ConnectivityState.FULL;

        if (online) {
            status_image.icon_name = "network-wireless-signal-good-symbolic";
            string? name = null;
            if (client.primary_connection != null) {
                name = client.primary_connection.id;
            }

            status_label.label = name != null ? _("Connected to %s").printf (name) : _("Connected");
        } else if (client.state == NM.State.CONNECTING) {
            status_image.icon_name = "network-wireless-acquiring-symbolic";
            status_label.label = _("Connecting…");
        } else {
            status_image.icon_name = "network-offline-symbolic";
            status_label.label = _("Not connected");
        }

        next_button.sensitive = online && !connecting;
    }

    /** One entry per network name: the strongest access point wins. */
    private class Network : Object {
        public string ssid;
        public NM.AccessPoint ap;
        public bool secured;
        public bool enterprise;
        public uint8 strength;
    }

    private void rebuild_list () {
        Network? selected_before = null;
        var selected_row = network_list.get_selected_row ();
        if (selected_row != null) {
            selected_before = selected_row.get_data<Network> ("network");
        }

        Network? reselect = null;
        var best = new HashTable<string, Network> (str_hash, str_equal);

        if (wifi != null) {
            foreach (unowned NM.AccessPoint ap in wifi.get_access_points ()) {
                if (ap.ssid == null) {
                    continue;
                }

                string ssid = NM.Utils.ssid_to_utf8 (ap.ssid.get_data ());
                if (ssid == "") {
                    continue;
                }

                var existing = best.lookup (ssid);
                if (existing != null && existing.strength >= ap.strength) {
                    continue;
                }

                var network = new Network () {
                    ssid = ssid,
                    ap = ap,
                    secured = ap.flags != NM.@80211ApFlags.NONE || ap.wpa_flags != NM.@80211ApSecurityFlags.NONE || ap.rsn_flags != NM.@80211ApSecurityFlags.NONE,
                    enterprise = ((ap.wpa_flags | ap.rsn_flags) & NM.@80211ApSecurityFlags.KEY_MGMT_802_1X) != 0,
                    strength = ap.strength
                };
                best.replace (ssid, network);
            }
        }

        var networks = new GenericArray<Network> ();
        best.foreach ((key, network) => networks.add (network));
        networks.sort ((a, b) => (int) b.strength - (int) a.strength);

        Gtk.Widget? child;
        while ((child = network_list.get_first_child ()) != null) {
            network_list.remove (child);
        }

        empty_label.visible = networks.length == 0;

        for (int i = 0; i < networks.length; i++) {
            var network = networks[i];
            var row = new Gtk.ListBoxRow () {
                child = build_row (network),
                sensitive = !network.enterprise
            };
            row.set_data<Network> ("network", network);
            network_list.append (row);

            if (selected_before != null && selected_before.ssid == network.ssid) {
                reselect = network;
                network_list.select_row (row);
            }
        }
    }

    private Gtk.Widget build_row (Network network) {
        string signal_icon;
        if (network.strength > 75) {
            signal_icon = "network-wireless-signal-excellent-symbolic";
        } else if (network.strength > 50) {
            signal_icon = "network-wireless-signal-good-symbolic";
        } else if (network.strength > 25) {
            signal_icon = "network-wireless-signal-ok-symbolic";
        } else {
            signal_icon = "network-wireless-signal-weak-symbolic";
        }

        var name_label = new Gtk.Label (network.ssid) {
            xalign = 0,
            hexpand = true,
            ellipsize = END
        };

        var box = new Gtk.Box (HORIZONTAL, 6);
        box.append (new Gtk.Image.from_icon_name (signal_icon));
        box.append (name_label);

        if (network.enterprise) {
            var note = new Gtk.Label (_("Not supported here"));
            note.add_css_class (Granite.CssClass.DIM);
            box.append (note);
        } else if (network.secured) {
            box.append (new Gtk.Image.from_icon_name ("channel-secure-symbolic"));
        }

        return box;
    }

    private Network? selected_network () {
        var row = network_list.get_selected_row ();
        return row != null ? row.get_data<Network> ("network") : null;
    }

    private void on_row_selected (Gtk.ListBoxRow? row) {
        var network = selected_network ();
        error_label.visible = false;
        password_entry.text = "";
        password_revealer.reveal_child = network != null && network.secured;
        update_connect_sensitivity ();
        if (network != null && network.secured) {
            // The entry is only mapped once the revealer has opened
            Idle.add (() => {
                password_entry.grab_focus ();
                return Source.REMOVE;
            });
        }
    }

    private void update_connect_sensitivity () {
        var network = selected_network ();
        connect_button.sensitive = !connecting && network != null
            && (!network.secured || password_entry.text.length >= 8);
    }

    private async void connect_selected () {
        var network = selected_network ();
        if (network == null || wifi == null || connecting) {
            return;
        }

        connecting = true;
        spinner.spinning = true;
        error_label.visible = false;
        connect_button.sensitive = false;
        next_button.sensitive = false;

        NM.Connection connection = NM.SimpleConnection.new ();

        var s_con = new NM.SettingConnection ();
        s_con.id = network.ssid;
        s_con.type = "802-11-wireless";
        s_con.uuid = NM.Utils.uuid_generate ();
        connection.add_setting (s_con);

        var s_wifi = new NM.SettingWireless ();
        s_wifi.ssid = network.ap.ssid;
        connection.add_setting (s_wifi);

        if (network.secured) {
            var s_sec = new NM.SettingWirelessSecurity ();
            bool sae = ((network.ap.rsn_flags & NM.@80211ApSecurityFlags.KEY_MGMT_SAE) != 0)
                && ((network.ap.rsn_flags & NM.@80211ApSecurityFlags.KEY_MGMT_PSK) == 0);
            s_sec.key_mgmt = sae ? "sae" : "wpa-psk";
            s_sec.psk = password_entry.text;
            connection.add_setting (s_sec);
        }

        try {
            var active = yield client.add_and_activate_connection_async (connection, wifi, network.ap.get_path (), null);
            yield wait_for_activation (active);
            password_revealer.reveal_child = false;
        } catch (Error e) {
            show_error (_("Could not connect to %s. Check the password and try again.").printf (network.ssid));
            warning ("Wi-Fi connection failed: %s", e.message);
        }

        connecting = false;
        spinner.spinning = false;
        update_connect_sensitivity ();
        update_status ();
    }

    private async void wait_for_activation (NM.ActiveConnection active) throws Error {
        if (active.state == NM.ActiveConnectionState.ACTIVATED) {
            return;
        }

        bool failed = false;
        ulong handler = active.state_changed.connect ((state, reason) => {
            if (state == NM.ActiveConnectionState.ACTIVATED) {
                wait_for_activation.callback ();
            } else if (state == NM.ActiveConnectionState.DEACTIVATED || state == NM.ActiveConnectionState.DEACTIVATING) {
                failed = true;
                wait_for_activation.callback ();
            }
        });

        // Give up after a while so the view never stays stuck
        uint timeout = Timeout.add_seconds (45, () => {
            failed = true;
            wait_for_activation.callback ();
            return Source.REMOVE;
        });

        yield;

        Source.remove (timeout);
        active.disconnect (handler);

        if (failed) {
            throw new IOError.FAILED ("Activation failed");
        }
    }

    private void show_error (string message) {
        error_label.label = message;
        error_label.visible = true;
        password_revealer.reveal_child = true;
    }
}
