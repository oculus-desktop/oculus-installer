/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/** When things happen in the splash, in seconds from the start. */
namespace Installer.Splash.Timeline {
    /** When each ribbon starts to move. */
    private const double[] STARTS = { 0.2, 0.7, 1.2 };

    /** How long each ribbon takes to settle. */
    public const double TRAVEL_TIME = 3.6;

    /** How far past the edge of the screen a ribbon starts, in logo units. */
    public const double OFFSCREEN_MARGIN = 120.0;

    /** When the last ribbon has become its arm. */
    public const double LANDED = 4.8;

    /** When the whole splash is over. */
    public const double TOTAL = 7.3;

    /** The moment drawn when animations are turned off. */
    public const double STILL = 6.8;

    /** 0..1 progress of a ribbon's head along its guide: fast at first, slowing as it settles. */
    public double progress (int arm, double t) {
        double x = double.max (0.0, double.min (1.0, (t - STARTS[arm]) / TRAVEL_TIME));
        return 1.0 - Math.pow (1.0 - x, 2.2);
    }

    public double glow (double t) {
        return 0.9 * smoothstep ((t - (LANDED - 0.2)) / 1.0);
    }

    public double shadow (double t) {
        return smoothstep ((t - (LANDED - 0.2)) / 1.0);
    }

    public double rim (double t) {
        return smoothstep ((t - LANDED) / 1.0);
    }

    public double edges (double t) {
        return smoothstep ((t - LANDED) / 0.6);
    }

    public double wordmark (double t) {
        return smoothstep ((t - (LANDED + 0.5)) / 1.2);
    }
}
