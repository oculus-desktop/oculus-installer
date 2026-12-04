/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/**
 * Geometry of the startup splash: three ribbons that start straight, bend, and settle as the three arms of the
 * Oculus logo. No GTK or Cairo in here, so it can be unit tested. All lengths are in "logo units" (the logo's
 * outer radius is 222).
 */
namespace Installer.Splash {
    public const double DEG = Math.PI / 180.0;

    /** Number of segments each ribbon edge is sampled into. */
    public const int SEGMENTS = 96;

    /** Number of doubles in an outline buffer: outer edge points followed by inner edge points. */
    public const int OUTLINE_SIZE = (SEGMENTS + 1) * 4;

    /** Smooth 0..1 ramp. */
    public double smoothstep (double x) {
        double c = double.max (0.0, double.min (1.0, x));
        return c * c * (3.0 - 2.0 * c);
    }

    private void rotate_vec (double x, double y, double angle, out double rx, out double ry) {
        double c = Math.cos (angle);
        double s = Math.sin (angle);
        rx = x * c - y * s;
        ry = x * s + y * c;
    }

    /**
     * One logo arm is the area between two spirals, swept over 270 degrees, pointed at both ends. The outer edge
     * is an Archimedean spiral from the inner circle out to the outer circle, the inner edge starts later.
     */
    public class ArmProfile {
        public const double INNER_RADIUS = 112.0;
        public const double OUTER_RADIUS = 220.0;
        public const double SLOPE = 0.72; // radius gained per degree along both spirals
        public const double SPAN = 270.0; // degrees swept by one arm

        public static double outer (double deg) {
            return double.min (OUTER_RADIUS, INNER_RADIUS + SLOPE * deg);
        }

        public static double inner (double deg) {
            return double.max (INNER_RADIUS, INNER_RADIUS + SLOPE * (deg - 120.0));
        }

        public static double center (double deg) {
            return (outer (deg) + inner (deg)) / 2.0;
        }

        public static double width (double deg) {
            return outer (deg) - inner (deg);
        }
    }

    /** Arc length along the middle of an arm, with a lookup from length back to angle. */
    public class Centerline : Object {
        private const int STEPS = 1080;
        private double[] thetas = new double[STEPS + 1];
        private double[] arcs = new double[STEPS + 1];

        public double length { get; private set; }

        public Centerline () {
            for (int i = 0; i <= STEPS; i++) {
                thetas[i] = ArmProfile.SPAN * i / STEPS;
            }

            for (int i = 1; i <= STEPS; i++) {
                double a = thetas[i - 1];
                double b = thetas[i];
                double mid = (a + b) / 2.0;
                double dr = (ArmProfile.center (b) - ArmProfile.center (a)) / ((b - a) * DEG);
                arcs[i] = arcs[i - 1] + Math.hypot (ArmProfile.center (mid), dr) * (b - a) * DEG;
            }

            length = arcs[STEPS];
        }

        /** Angle in degrees at the given distance from the tail of the ribbon. */
        public double theta_at (double s) {
            if (s <= 0.0) {
                return 0.0;
            }

            if (s >= length) {
                return ArmProfile.SPAN;
            }

            int lo = 0;
            int hi = STEPS;
            while (hi - lo > 1) {
                int mid = (lo + hi) >> 1;
                if (arcs[mid] < s) {
                    lo = mid;
                } else {
                    hi = mid;
                }
            }

            return thetas[lo] + (thetas[hi] - thetas[lo]) * (s - arcs[lo]) / (arcs[hi] - arcs[lo]);
        }
    }

    /**
     * The path one ribbon follows: a straight line from a corner of the screen, a smooth bend, then the arm's own
     * centerline. The ribbon's head moves along it and its body follows, so it is straight on the straight part and
     * curves as it goes around.
     */
    public class Guide : Object {
        private const int BEND_STEPS = 200;
        private const double BEND_LENGTH_IN = 300.0; // distance from the start of the bend to the arm's tail
        private const double BLEND = 260.0;          // distance over which the cross direction eases to radial

        public Centerline centerline { get; construct; }

        /** Length of the bend between the straight line and the arm. */
        public double bend_length { get; private set; }

        /** Length of the straight line from the corner to the start of the bend. */
        public double lead_length { get; private set; }

        private double angle;
        private double dir_x;
        private double dir_y;
        private double start_x;
        private double start_y;
        private double[] bx = new double[4];
        private double[] by = new double[4];
        private double[] bend_arcs = new double[BEND_STEPS + 1];
        private double radial_x;
        private double radial_y;

        public Guide (Centerline centerline, int arm, double corner_x, double corner_y) {
            Object (centerline: centerline);

            angle = 120.0 * arm * DEG;

            // Unit tangent at the tail of the arm
            double dr0 = (ArmProfile.center (0.1) - ArmProfile.center (0.0)) / (0.1 * DEG);
            double r0 = ArmProfile.center (0.0);
            double tl = Math.hypot (dr0, r0);
            double tx;
            double ty;
            rotate_vec (dr0 / tl, r0 / tl, angle, out tx, out ty);

            double tip_x;
            double tip_y;
            rotate_vec (ArmProfile.INNER_RADIUS, 0.0, angle, out tip_x, out tip_y);
            rotate_vec (1.0, 0.0, angle, out radial_x, out radial_y);

            double len = Math.hypot (tip_x - corner_x, tip_y - corner_y);
            dir_x = (tip_x - corner_x) / len;
            dir_y = (tip_y - corner_y) / len;
            start_x = tip_x - dir_x * BEND_LENGTH_IN;
            start_y = tip_y - dir_y * BEND_LENGTH_IN;
            lead_length = Math.hypot (start_x - corner_x, start_y - corner_y);

            double d = 0.45 * BEND_LENGTH_IN;
            bx[0] = start_x;
            by[0] = start_y;
            bx[1] = start_x + dir_x * d;
            by[1] = start_y + dir_y * d;
            bx[2] = tip_x - tx * d;
            by[2] = tip_y - ty * d;
            bx[3] = tip_x;
            by[3] = tip_y;

            double px = bx[0];
            double py = by[0];
            for (int i = 1; i <= BEND_STEPS; i++) {
                double x;
                double y;
                bezier (i / (double) BEND_STEPS, out x, out y);
                bend_arcs[i] = bend_arcs[i - 1] + Math.hypot (x - px, y - py);
                px = x;
                py = y;
            }

            bend_length = bend_arcs[BEND_STEPS];
        }

        private void bezier (double u, out double x, out double y) {
            double v = 1.0 - u;
            x = v * v * v * bx[0] + 3 * v * v * u * bx[1] + 3 * v * u * u * bx[2] + u * u * u * bx[3];
            y = v * v * v * by[0] + 3 * v * v * u * by[1] + 3 * v * u * u * by[2] + u * u * u * by[3];
        }

        private void bezier_tangent (double u, out double x, out double y) {
            double v = 1.0 - u;
            double tx = 3 * v * v * (bx[1] - bx[0]) + 6 * v * u * (bx[2] - bx[1]) + 3 * u * u * (bx[3] - bx[2]);
            double ty = 3 * v * v * (by[1] - by[0]) + 6 * v * u * (by[2] - by[1]) + 3 * u * u * (by[3] - by[2]);
            double l = Math.hypot (tx, ty);
            x = tx / l;
            y = ty / l;
        }

        /** Distance the head travels from fully off screen to the ribbon lying exactly on the arm. */
        public double travel (double margin) {
            return lead_length + margin + bend_length + centerline.length;
        }

        /**
         * The point at distance sg along the guide (0 is the start of the bend, negative is on the straight part)
         * and the unit direction across the ribbon there.
         */
        public void sample (double sg, out double px, out double py, out double dx, out double dy) {
            double tx;
            double ty;

            if (sg > bend_length) {
                double th = centerline.theta_at (sg - bend_length) * DEG;
                double r = ArmProfile.center (th / DEG);
                rotate_vec (r * Math.cos (th), r * Math.sin (th), angle, out px, out py);
                rotate_vec (Math.cos (th), Math.sin (th), angle, out dx, out dy);
                return;
            }

            if (sg < 0.0) {
                px = start_x + dir_x * sg;
                py = start_y + dir_y * sg;
                tx = dir_x;
                ty = dir_y;
            } else {
                int lo = 0;
                int hi = BEND_STEPS;
                while (hi - lo > 1) {
                    int mid = (lo + hi) >> 1;
                    if (bend_arcs[mid] < sg) {
                        lo = mid;
                    } else {
                        hi = mid;
                    }
                }

                double u = (lo + (sg - bend_arcs[lo]) / (bend_arcs[hi] - bend_arcs[lo])) / BEND_STEPS;
                bezier (u, out px, out py);
                bezier_tangent (u, out tx, out ty);
            }

            // Normal to the path, easing into the radial direction the arm uses so the ribbon edges join up
            double be = smoothstep ((sg - (bend_length - BLEND)) / BLEND);
            double nx = ty * (1.0 - be) + radial_x * be;
            double ny = -tx * (1.0 - be) + radial_y * be;
            double nl = Math.hypot (nx, ny);
            dx = nx / nl;
            dy = ny / nl;
        }

        /**
         * Writes the outline of the ribbon whose head is at distance head_sg along the guide. The first
         * (SEGMENTS + 1) points are the outer edge from tail to head, the next (SEGMENTS + 1) the inner edge.
         */
        public void outline (double head_sg, double[] pts) {
            double total = centerline.length;
            double tail_sg = head_sg - total;
            int n = SEGMENTS + 1;

            for (int i = 0; i < n; i++) {
                double m = total * i / SEGMENTS;
                double px;
                double py;
                double dx;
                double dy;
                sample (tail_sg + m, out px, out py, out dx, out dy);
                double half = ArmProfile.width (centerline.theta_at (m)) / 2.0;
                pts[2 * i] = px + dx * half;
                pts[2 * i + 1] = py + dy * half;
                pts[2 * (n + i)] = px - dx * half;
                pts[2 * (n + i) + 1] = py - dy * half;
            }
        }
    }
}
