/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

using Installer.Splash;

// Renders frames of the splash to PNG files (when a directory is given) and checks that they are not blank.

int count_bright (Cairo.ImageSurface surface) {
    surface.flush ();
    unowned uchar[] data = surface.get_data ();
    int stride = surface.get_stride ();
    int bright = 0;
    for (int y = 0; y < surface.get_height (); y++) {
        for (int x = 0; x < surface.get_width (); x++) {
            int o = y * stride + x * 4;
            if (data[o] + data[o + 1] + data[o + 2] > 300) {
                bright++;
            }
        }
    }

    return bright;
}

string? out_dir = null;

void test_frames () {
    var painter = new SplashPainter ();
    double[] times = { 0.0, 1.5, 3.0, 4.5, 6.0, Timeline.TOTAL };

    foreach (double t in times) {
        var surface = new Cairo.ImageSurface (Cairo.Format.ARGB32, 1280, 720);
        var cr = new Cairo.Context (surface);
        painter.paint (cr, 1280, 720, t);
        int bright = count_bright (surface);
        Test.message ("t=%.1f bright=%d", t, bright);

        if (out_dir != null) {
            surface.write_to_png (Path.build_filename (out_dir, "splash-%03d.png".printf ((int) (t * 10))));
        }

        // The first frame is still dark
        if (t >= 1.5) {
            assert_cmpint (bright, CompareOperator.GE, 5000);
        }
    }
}

public int main (string[] args) {
    Test.init (ref args);
    out_dir = args.length > 1 ? args[1] : null;
    Test.add_func ("/splash/frames", test_frames);
    return Test.run ();
}
