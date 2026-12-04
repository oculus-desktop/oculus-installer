/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/** A full screen window that plays the ribbon animation, then hands over to the installer. */
public class Installer.Splash.SplashWindow : Gtk.Window {
    public signal void finished ();

    private SplashArea area;
    private bool closing = false;

    construct {
        decorated = false;
        fullscreened = true;
        title = "Oculus Desktop";
        add_css_class ("oculus-splash");

        area = new SplashArea ();
        child = area;
        area.finished.connect (() => finished ());

        var keys = new Gtk.EventControllerKey ();
        keys.key_pressed.connect ((keyval) => {
            if (keyval == Gdk.Key.Escape || keyval == Gdk.Key.space || keyval == Gdk.Key.Return) {
                area.skip ();
                return Gdk.EVENT_STOP;
            }

            return Gdk.EVENT_PROPAGATE;
        });
        ((Gtk.Widget) this).add_controller (keys);

        var click = new Gtk.GestureClick ();
        click.pressed.connect (() => area.skip ());
        area.add_controller (click);

        ((Gtk.Widget) this).realize.connect (() => {
            var surface = get_surface ();
            if (surface != null) {
                surface.set_cursor (new Gdk.Cursor.from_name ("none", null));
            }
        });
    }

    /** Fades the window out, then closes it. */
    public void fade_out_and_close () {
        if (closing) {
            return;
        }

        closing = true;
        var animation = new Adw.TimedAnimation (
            this, 1.0, 0.0, 450,
            new Adw.CallbackAnimationTarget ((value) => opacity = value)
        );
        animation.done.connect (() => close ());
        animation.play ();
    }
}
