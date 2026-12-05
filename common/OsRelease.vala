/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 *
 * Operating system detection for existing partitions: parses an os-release file found on a
 * partition and maps it to an icon shown next to that partition in the installer.
 */

namespace InstallerDaemon.OsRelease {
    /** Candidate os-release locations relative to a partition's (or btrfs subvolume's) root. */
    public const string[] RELEASE_FILES = { "etc/os-release", "usr/lib/os-release" };

    /** Directories under a btrfs top-level volume that commonly hold the root subvolume (Fedora, Ubuntu). */
    public const string[] BTRFS_SUBVOLUMES = { "", "root", "@", "@root" };

    /** An ostree/bootc deployment keeps its tree below ostree/deploy/<stateroot>/deploy/<checksum>.<n>/. */
    public const string OSTREE_DEPLOY_DIR = "ostree/deploy";

    /**
     * Parses os-release contents (KEY=value or KEY="value", `#` comments).
     * Missing keys come back as empty strings; ID is lower-cased.
     */
    public void parse (string contents, out string id, out string pretty_name, out string id_like) {
        id = "";
        pretty_name = "";
        id_like = "";
        string name = "";

        foreach (unowned string raw_line in contents.split ("\n")) {
            string line = raw_line.strip ();
            if (line == "" || line.has_prefix ("#")) {
                continue;
            }

            int eq = line.index_of_char ('=');
            if (eq < 1) {
                continue;
            }

            string key = line.substring (0, eq).strip ();
            string value = unquote (line.substring (eq + 1).strip ());

            switch (key) {
                case "ID":
                    id = value.down ();
                    break;
                case "ID_LIKE":
                    id_like = value.down ();
                    break;
                case "PRETTY_NAME":
                    pretty_name = value;
                    break;
                case "NAME":
                    name = value;
                    break;
            }
        }

        if (pretty_name == "") {
            pretty_name = name;
        }
    }

    private string unquote (string value) {
        if (value.length >= 2 && ((value.has_prefix ("\"") && value.has_suffix ("\""))
            || (value.has_prefix ("'") && value.has_suffix ("'")))) {
            return value.substring (1, value.length - 2).replace ("\\\"", "\"").replace ("\\\\", "\\");
        }

        return value;
    }

    /**
     * Icon name (bundled in the installer's resources) for a detected OS id.
     * Unknown distributions fall back to the first known ID_LIKE entry, then the generic Linux icon.
     */
    public string icon_name (string id, string id_like) {
        string? exact = icon_for_id (id);
        if (exact != null) {
            return exact;
        }

        foreach (unowned string parent in id_like.split (" ")) {
            string? inherited = icon_for_id (parent.strip ());
            if (inherited != null) {
                return inherited;
            }
        }

        return "os-linux";
    }

    private string? icon_for_id (string id) {
        switch (id) {
            case "oculus": return "os-linux-oculus";
            case "elementary": return "os-linux-elementary";
            case "fedora": return "os-linux-fedora";
            case "ubuntu": return "os-linux-ubuntu";
            case "debian": return "os-linux-debian";
            case "arch": return "os-linux-arch";
            case "manjaro": return "os-linux-manjaro";
            case "opensuse":
            case "opensuse-leap":
            case "opensuse-tumbleweed":
            case "opensuse-microos": return "os-linux-opensuse";
            case "windows": return "os-windows";
            case "macos": return "os-unix-mac";
            default: return null;
        }
    }

    /** Whether `id` is plausible enough to show (a malformed file must not put garbage in the UI). */
    public bool is_valid_id (string id) {
        if (id == "" || id.length > 64) {
            return false;
        }

        for (int i = 0; i < id.length; i++) {
            char c = id[i];
            if (!(c.isalnum () || c == '-' || c == '_' || c == '.')) {
                return false;
            }
        }

        return true;
    }
}
