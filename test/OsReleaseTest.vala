/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

void parse_check (string contents, string want_id, string want_pretty, string want_like) {
    string id, pretty, like;
    InstallerDaemon.OsRelease.parse (contents, out id, out pretty, out like);
    assert_cmpstr (id, CompareOperator.EQ, want_id);
    assert_cmpstr (pretty, CompareOperator.EQ, want_pretty);
    assert_cmpstr (like, CompareOperator.EQ, want_like);
}

void test_oculus () {
    parse_check ("NAME=\"Oculus Desktop\"\nPRETTY_NAME=\"Oculus Desktop 27.0\"\nID=oculus\nID_LIKE=fedora\n",
        "oculus", "Oculus Desktop 27.0", "fedora");
    assert_cmpstr (InstallerDaemon.OsRelease.icon_name ("oculus", "fedora"), CompareOperator.EQ, "os-linux-oculus");
}

void test_elementary () {
    parse_check ("# comment\nNAME=\"elementary OS\"\nPRETTY_NAME=\"elementary OS 8.1\"\nID=elementary\nID_LIKE=\"ubuntu debian\"\n",
        "elementary", "elementary OS 8.1", "ubuntu debian");
    assert_cmpstr (InstallerDaemon.OsRelease.icon_name ("elementary", "ubuntu debian"), CompareOperator.EQ, "os-linux-elementary");
}

void test_fallbacks () {
    // Unknown derivative: inherits the first known ID_LIKE parent
    assert_cmpstr (InstallerDaemon.OsRelease.icon_name ("pop", "ubuntu debian"), CompareOperator.EQ, "os-linux-ubuntu");
    assert_cmpstr (InstallerDaemon.OsRelease.icon_name ("nobara", "fedora"), CompareOperator.EQ, "os-linux-fedora");
    // Entirely unknown: generic Linux
    assert_cmpstr (InstallerDaemon.OsRelease.icon_name ("gentoo", ""), CompareOperator.EQ, "os-linux");
    assert_cmpstr (InstallerDaemon.OsRelease.icon_name ("opensuse-tumbleweed", "opensuse suse"), CompareOperator.EQ, "os-linux-opensuse");
    assert_cmpstr (InstallerDaemon.OsRelease.icon_name ("windows", ""), CompareOperator.EQ, "os-windows");
}

void test_name_fallback_and_quotes () {
    // PRETTY_NAME missing: falls back to NAME; single quotes and mixed-case ID are handled
    parse_check ("NAME='Arch Linux'\nID=Arch\n", "arch", "Arch Linux", "");
    // Garbage lines are ignored
    parse_check ("\n=\nnonsense\nID=\n", "", "", "");
}

void test_id_validation () {
    assert_true (InstallerDaemon.OsRelease.is_valid_id ("oculus"));
    assert_true (InstallerDaemon.OsRelease.is_valid_id ("opensuse-leap"));
    assert_false (InstallerDaemon.OsRelease.is_valid_id (""));
    assert_false (InstallerDaemon.OsRelease.is_valid_id ("bad id"));
    assert_false (InstallerDaemon.OsRelease.is_valid_id ("../x"));
}

public int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/os-release/oculus", test_oculus);
    Test.add_func ("/os-release/elementary", test_elementary);
    Test.add_func ("/os-release/fallbacks", test_fallbacks);
    Test.add_func ("/os-release/name-fallback-and-quotes", test_name_fallback_and_quotes);
    Test.add_func ("/os-release/id-validation", test_id_validation);
    return Test.run ();
}
