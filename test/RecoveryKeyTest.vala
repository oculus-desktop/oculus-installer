/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

// A stand-in for the OS's word list: "11111\tword0" lines, the layout of the EFF list
private string word_list (int length) {
    var contents = new StringBuilder ();
    for (int i = 0; i < length; i++) {
        contents.append_printf ("%d\tword%d\n", 10000 + i, i);
    }

    try {
        string path;
        FileUtils.close (FileUtils.open_tmp ("wordlist-XXXXXX", out path));
        FileUtils.set_contents (path, contents.str);
        return path;
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void test_twenty_words_from_the_list () {
    var path = word_list (7776);
    try {
        var first = RecoveryKey.generate (path);
        var second = RecoveryKey.generate (path);
        var words = first.split (" ");
        assert (words.length == 20);
        foreach (unowned string word in words) {
            assert (word.has_prefix ("word"));
            var number = int.parse (word.substring (4));
            assert (number >= 0 && number < 7776);
        }

        assert (first != second);
    } catch (Error e) {
        error ("%s", e.message);
    }

    FileUtils.unlink (path);
}

// A short or missing list would make keys that are easy to guess
private void test_refuses_a_wrong_list () {
    var path = word_list (7775);
    try {
        RecoveryKey.generate (path);
        assert_not_reached ();
    } catch (Error e) {
        assert (e is IOError.FAILED);
    }

    FileUtils.unlink (path);

    try {
        RecoveryKey.generate (path);
        assert_not_reached ();
    } catch (Error e) {
        assert (e is FileError.NOENT);
    }
}

public static int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/recovery-key/words", test_twenty_words_from_the_list);
    Test.add_func ("/recovery-key/wrong-list", test_refuses_a_wrong_list);
    return Test.run ();
}
