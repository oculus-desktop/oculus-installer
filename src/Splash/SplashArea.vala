/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/** Plays the splash animation on the frame clock. Emits finished when it has played to the end. */
public class Installer.Splash.SplashArea : Gtk.DrawingArea {
    public signal void finished ();

    private SplashPainter painter = new SplashPainter ();
    private int64 start_time = 0;
    private double elapsed = 0.0;
    private uint tick_id = 0;
    private bool is_done = false;
    private bool animate = true;

    construct {
        hexpand = true;
        vexpand = true;
        set_draw_func (draw);

        var settings = Gtk.Settings.get_default ();
        animate = settings == null || settings.gtk_enable_animations;
        if (!animate) {
            // Reduced motion: show the finished logo and leave
            elapsed = Timeline.STILL;
        }
    }

    public override void map () {
        base.map ();

        if (!animate) {
            Timeout.add (1200, () => {
                finish ();
                return Source.REMOVE;
            });
            return;
        }

        tick_id = add_tick_callback ((widget, clock) => {
            int64 now = clock.get_frame_time ();
            if (start_time == 0) {
                start_time = now;
            }

            elapsed = (now - start_time) / 1000000.0;
            queue_draw ();

            if (elapsed >= Timeline.TOTAL) {
                tick_id = 0;
                finish ();
                return Source.REMOVE;
            }

            return Source.CONTINUE;
        });
    }

    public override void unmap () {
        if (tick_id != 0) {
            remove_tick_callback (tick_id);
            tick_id = 0;
        }

        base.unmap ();
    }

    /** Ends the animation early. */
    public void skip () {
        if (tick_id != 0) {
            remove_tick_callback (tick_id);
            tick_id = 0;
        }

        elapsed = Timeline.STILL;
        queue_draw ();
        finish ();
    }

    private void finish () {
        if (!is_done) {
            is_done = true;
            finished ();
        }
    }

    private void draw (Gtk.DrawingArea area, Cairo.Context cr, int width, int height) {
        painter.paint (cr, width, height, elapsed);
    }
}
