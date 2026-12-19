/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/* Recovery keys of English words, the same as os-image's recovery_words.py makes: as hard to guess as systemd's
 * 256 bit letter keys, and possible to type. The word list comes with the OS. */
namespace RecoveryKey {
    public const string WORDLIST = "/usr/share/oculus/wordlist/eff_large_wordlist.txt";
    /* 20 words from 7776 are 258 bits */
    private const int WORDS = 20;
    private const int LIST_LENGTH = 7776;

    public static string generate (string path = WORDLIST) throws GLib.Error {
        string contents;
        GLib.FileUtils.get_contents (path, out contents);

        string[] words = {};
        foreach (unowned string line in contents.split ("\n")) {
            var columns = line.split ("\t");
            if (columns.length == 2) {
                words += columns[1].strip ();
            }
        }

        if (words.length != LIST_LENGTH) {
            throw new GLib.IOError.FAILED ("%s is not the word list".printf (path));
        }

        var random = GLib.File.new_for_path ("/dev/urandom").read ();
        /* Numbers past the last whole multiple of the list's length are drawn again, so that no word is likelier */
        const uint LIMIT = 65536 - 65536 % LIST_LENGTH;
        string[] chosen = {};
        while (chosen.length < WORDS) {
            var bytes = new uint8[2];
            size_t read;
            random.read_all (bytes, out read);
            uint number = bytes[0] << 8 | bytes[1];
            if (number < LIMIT) {
                chosen += words[number % LIST_LENGTH];
            }
        }

        return string.joinv (" ", chosen);
    }
}
