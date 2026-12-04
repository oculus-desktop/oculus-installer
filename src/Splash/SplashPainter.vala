/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/**
 * Draws one frame of the startup splash with Cairo. Needs no GTK, so a frame can also be rendered to an image
 * (see test/SplashRender.vala).
 */
public class Installer.Splash.SplashPainter : Object {
    // The design is laid out for a 680 x 383 screen; everything is scaled from that.
    private const double DESIGN_WIDTH = 680.0;
    private const double DESIGN_HEIGHT = 383.0;
    private const double LOGO_SCALE = 0.56;
    private const double LOGO_CENTER_Y = 146.0;
    private const double WORDMARK_BASELINE_Y = 338.0;

    private Centerline centerline = new Centerline ();
    private Guide[] guides = new Guide[3];
    private double[] pts = new double[OUTLINE_SIZE];
    private int laid_out_width = -1;
    private int laid_out_height = -1;

    private void lay_out (int width, int height) {
        if (width == laid_out_width && height == laid_out_height) {
            return;
        }

        laid_out_width = width;
        laid_out_height = height;

        // The corners of the screen in logo units, with some room so a ribbon starts fully out of sight
        double cx = width / 2.0;
        double cy = height * LOGO_CENTER_Y / DESIGN_HEIGHT;
        double u = unit_scale (width, height);
        double left = -cx / u * 1.1;
        double right = (width - cx) / u * 1.1;
        double top = -cy / u * 1.1;
        double bottom = (height - cy) / u * 1.1;

        guides[0] = new Guide (centerline, 0, left, top);
        guides[1] = new Guide (centerline, 1, right, bottom);
        guides[2] = new Guide (centerline, 2, left, bottom);
    }

    private static double design_scale (int width, int height) {
        return double.min (width / DESIGN_WIDTH, height / DESIGN_HEIGHT);
    }

    /** Pixels per logo unit. */
    private static double unit_scale (int width, int height) {
        return design_scale (width, height) * LOGO_SCALE;
    }

    private static void stop (Cairo.Pattern pattern, double offset, uint32 rgb, double alpha = 1.0) {
        pattern.add_color_stop_rgba (
            offset,
            ((rgb >> 16) & 0xFF) / 255.0,
            ((rgb >> 8) & 0xFF) / 255.0,
            (rgb & 0xFF) / 255.0,
            alpha
        );
    }

    private static Cairo.Pattern arm_gradient (int arm) {
        var pattern = new Cairo.Pattern.linear (-203.5, -117.5, 47.5, 82.3);
        switch (arm) {
            case 0:
                stop (pattern, 0.0, 0xDCC8FC);
                stop (pattern, 0.5, 0x8B5CF6);
                stop (pattern, 1.0, 0x4F46E5);
                break;
            case 1:
                stop (pattern, 0.0, 0x7BA3F8);
                stop (pattern, 0.5, 0x3B6FE8);
                stop (pattern, 1.0, 0x2B2FB5);
                break;
            default:
                stop (pattern, 0.0, 0xA99BFA);
                stop (pattern, 0.5, 0x6D5BF0);
                stop (pattern, 1.0, 0x3F37C0);
                break;
        }

        // The gradient is defined in the frame of arm 0; each arm uses it turned by its own angle
        var matrix = Cairo.Matrix.identity ();
        matrix.rotate (-120.0 * arm * DEG);
        pattern.set_matrix (matrix);
        return pattern;
    }

    private static void ring_path (Cairo.Context cr, double cx, double cy, double outer, double inner) {
        cr.new_path ();
        cr.arc (cx, cy, outer, 0, 2 * Math.PI);
        cr.new_sub_path ();
        cr.arc (cx, cy, inner, 0, 2 * Math.PI);
    }

    private void fill_ribbon (Cairo.Context cr, int arm, double head_sg) {
        guides[arm].outline (head_sg, pts);

        int n = SEGMENTS + 1;
        cr.new_path ();
        cr.move_to (pts[0], pts[1]);
        for (int i = 1; i < n; i++) {
            cr.line_to (pts[2 * i], pts[2 * i + 1]);
        }

        for (int i = n - 1; i >= 0; i--) {
            cr.line_to (pts[2 * (n + i)], pts[2 * (n + i) + 1]);
        }

        cr.close_path ();
        cr.set_source (arm_gradient (arm));
        cr.fill ();
    }

    private static void edge_path (Cairo.Context cr) {
        cr.new_path ();
        cr.move_to (ArmProfile.INNER_RADIUS, 0.0);
        for (double deg = 2.5; deg <= 150.0; deg += 2.5) {
            double r = ArmProfile.outer (deg);
            cr.line_to (r * Math.cos (deg * DEG), r * Math.sin (deg * DEG));
        }
    }

    private void draw_wordmark (Cairo.Context cr, int width, int height, double alpha) {
        double s = design_scale (width, height);
        var layout = Pango.cairo_create_layout (cr);
        var font = Pango.FontDescription.from_string ("Inter, Sans");
        font.set_absolute_size (34.0 * s * Pango.SCALE);
        layout.set_font_description (font);
        layout.set_markup (
            "<span weight=\"bold\" foreground=\"#F1F3FA\" letter_spacing=\"%d\">oculus</span>".printf ((int) (0.5 * s * Pango.SCALE))
            + "<span weight=\"light\" foreground=\"#A3ABC2\" letter_spacing=\"%d\"> desktop</span>".printf ((int) (0.5 * s * Pango.SCALE)),
            -1
        );

        int text_width;
        int text_height;
        layout.get_pixel_size (out text_width, out text_height);
        double baseline = layout.get_baseline () / (double) Pango.SCALE;

        cr.save ();
        cr.push_group ();
        cr.move_to (
            (width - text_width) / 2.0,
            height * WORDMARK_BASELINE_Y / DESIGN_HEIGHT - baseline + 10.0 * s * (1.0 - alpha)
        );
        cr.set_source_rgb (1, 1, 1);
        Pango.cairo_show_layout (cr, layout);
        cr.pop_group_to_source ();
        cr.paint_with_alpha (alpha);
        cr.restore ();
    }

    /** Draws the splash at time t (seconds from the start) into a width x height area. */
    public void paint (Cairo.Context cr, int width, int height, double t) {
        lay_out (width, height);

        // Background
        var bg = new Cairo.Pattern.radial (
            width * 0.5, height * 0.42, 0.0,
            width * 0.5, height * 0.42, double.max (width, height) * 0.8
        );
        stop (bg, 0.0, 0x151B36);
        stop (bg, 1.0, 0x070A14);
        cr.set_source (bg);
        cr.paint ();

        cr.save ();
        cr.translate (width / 2.0, height * LOGO_CENTER_Y / DESIGN_HEIGHT);
        double u = unit_scale (width, height);
        cr.scale (u, u);

        double glow = Timeline.glow (t);
        if (glow > 0.0) {
            var gw = new Cairo.Pattern.radial (0, 0, 0, 0, 0, 340);
            stop (gw, 0.0, 0x8B5CF6, 0.4 * glow);
            stop (gw, 1.0, 0x8B5CF6, 0.0);
            cr.set_source (gw);
            cr.arc (0, 0, 340, 0, 2 * Math.PI);
            cr.fill ();
        }

        double shadow = Timeline.shadow (t);
        if (shadow > 0.0) {
            cr.save ();
            cr.set_fill_rule (Cairo.FillRule.EVEN_ODD);
            ring_path (cr, 0, 12, 222, 112);
            cr.set_source_rgba (0, 0, 0, 0.3 * shadow);
            cr.fill ();
            cr.restore ();
        }

        for (int arm = 0; arm < 3; arm++) {
            double travel = guides[arm].travel (Timeline.OFFSCREEN_MARGIN);
            double head = -(guides[arm].lead_length + Timeline.OFFSCREEN_MARGIN) + travel * Timeline.progress (arm, t);
            fill_ribbon (cr, arm, head);
        }

        double edges = Timeline.edges (t);
        if (edges > 0.0) {
            cr.save ();
            cr.set_fill_rule (Cairo.FillRule.EVEN_ODD);
            ring_path (cr, 0, 0, 222, 112);
            cr.clip ();
            for (int arm = 0; arm < 3; arm++) {
                cr.save ();
                cr.rotate (120.0 * arm * DEG);
                edge_path (cr);
                cr.set_line_cap (Cairo.LineCap.ROUND);
                cr.set_line_width (14);
                cr.set_source_rgba (0.035, 0.051, 0.086, 0.16 * edges);
                cr.stroke_preserve ();
                cr.set_line_cap (Cairo.LineCap.BUTT);
                cr.set_line_width (4);
                cr.set_source_rgba (0.035, 0.051, 0.086, 0.85 * edges);
                cr.stroke ();
                cr.restore ();
            }

            cr.restore ();
        }

        double rim = Timeline.rim (t);
        if (rim > 0.0) {
            var rp = new Cairo.Pattern.linear (0, -220, 0, 220);
            stop (rp, 0.0, 0xFFFFFF, 0.45 * rim);
            stop (rp, 1.0, 0xFFFFFF, 0.05 * rim);
            cr.set_source (rp);
            cr.set_line_width (2);
            cr.new_path ();
            cr.arc (0, 0, 219, 0, 2 * Math.PI);
            cr.stroke ();
        }

        cr.restore ();

        double word = Timeline.wordmark (t);
        if (word > 0.0) {
            draw_wordmark (cr, width, height, word);
        }
    }
}
