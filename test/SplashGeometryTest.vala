/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

using Installer.Splash;

void near (double actual, double expected, double tolerance, string what) {
    if ((actual - expected).abs () > tolerance) {
        Test.fail_printf ("%s: expected %f, got %f", what, expected, actual);
    }
}

void test_profile () {
    near (ArmProfile.outer (20), 126.4, 0.01, "outer(20)");
    near (ArmProfile.outer (90), 176.8, 0.01, "outer(90)");
    near (ArmProfile.outer (150), 220.0, 0.01, "outer(150)");
    near (ArmProfile.inner (180), 155.2, 0.01, "inner(180)");
    near (ArmProfile.inner (140), 126.4, 0.01, "inner(140)");
}

void test_centerline () {
    var line = new Centerline ();
    assert_cmpfloat (line.length, CompareOperator.GT, 500.0);
    near (line.theta_at (0), 0.0, 0.5, "theta at start");
    near (line.theta_at (line.length), ArmProfile.SPAN, 0.5, "theta at end");
    double previous = -1.0;
    for (int i = 0; i <= 50; i++) {
        double theta = line.theta_at (line.length * i / 50.0);
        assert_true (theta >= previous);
        previous = theta;
    }
}

void test_guides () {
    var line = new Centerline ();
    double[] corners = { -660, -300, 660, 440, -660, 440 };
    for (int arm = 0; arm < 3; arm++) {
        var guide = new Guide (line, arm, corners[2 * arm], corners[2 * arm + 1]);
        assert_true (guide.travel (Timeline.OFFSCREEN_MARGIN) > guide.lead_length);

        // The path is continuous: neighbouring samples are close together
        double px, py, dx, dy, lx = 0, ly = 0;
        for (int i = 0; i <= 200; i++) {
            double sg = -guide.lead_length + guide.travel (0) * i / 200.0;
            guide.sample (sg, out px, out py, out dx, out dy);
            assert_true (px == px);
            assert_true (py == py); // not NaN
            if (i > 0) {
                assert_cmpfloat (Math.hypot (px - lx, py - ly), CompareOperator.LT, 40.0);
            }

            lx = px;
            ly = py;
        }
    }
}

void test_timeline () {
    for (int arm = 0; arm < 3; arm++) {
        near (Timeline.progress (arm, 0.0), 0.0, 1e-9, "progress at 0");
        near (Timeline.progress (arm, Timeline.TOTAL), 1.0, 1e-6, "progress at end");
    }

    near (Timeline.wordmark (0.0), 0.0, 1e-9, "wordmark at 0");
    near (Timeline.wordmark (Timeline.TOTAL), 1.0, 1e-9, "wordmark at end");
    assert_cmpfloat (Timeline.STILL, CompareOperator.LE, Timeline.TOTAL);
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/splash/profile", test_profile);
    Test.add_func ("/splash/centerline", test_centerline);
    Test.add_func ("/splash/guides", test_guides);
    Test.add_func ("/splash/timeline", test_timeline);
    return Test.run ();
}
