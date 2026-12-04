/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

void test_fixture () {
    string? failure = InstallerDaemon.Lsblk.self_test ();
    assert_null (failure);
}

void test_old_lsblk_string_values () {
    // util-linux < 2.34 emitted sizes and flags as strings
    const string JSON = """{"blockdevices":[{"name":"vda","path":"/dev/vda","type":"disk","size":"1000000000","rm":"0","ro":"0","rota":"1","model":null,"serial":"abc_def","log-sec":"512","mountpoint":null}]}""";
    try {
        var info = InstallerDaemon.Lsblk.parse (JSON, false);
        assert_cmpint (info.physical_disks.length, CompareOperator.EQ, 1);
        assert_true (info.physical_disks[0].rotational);
        assert_false (info.physical_disks[0].removable);
        assert_cmpstr (info.physical_disks[0].name, CompareOperator.EQ, "abc def");
        assert_cmpuint ((uint) info.physical_disks[0].sectors, CompareOperator.EQ, 1953125);
    } catch (GLib.Error e) {
        Test.fail_printf ("%s", e.message);
    }
}

void test_live_medium_excluded () {
    const string JSON = """{"blockdevices":[{"name":"sr0","path":"/dev/sr0","type":"rom","size":1,"ro":true},
        {"name":"sdc","path":"/dev/sdc","type":"disk","size":1073741824,"ro":false,"mountpoints":["/run/install/repo"]}]}""";
    try {
        assert_cmpint (InstallerDaemon.Lsblk.parse (JSON, false).physical_disks.length, CompareOperator.EQ, 0);
    } catch (GLib.Error e) {
        Test.fail_printf ("%s", e.message);
    }
}

void test_invalid_json () {
    try {
        InstallerDaemon.Lsblk.parse ("{}", false);
        Test.fail ();
    } catch (GLib.Error e) {
    }
}

public static int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/lsblk/fixture", test_fixture);
    Test.add_func ("/lsblk/old-string-values", test_old_lsblk_string_values);
    Test.add_func ("/lsblk/live-medium-excluded", test_live_medium_excluded);
    Test.add_func ("/lsblk/invalid-json", test_invalid_json);
    return Test.run ();
}
