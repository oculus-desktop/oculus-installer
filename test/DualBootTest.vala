/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

// The mounted EFI partition of the case that is running
private string root;

private void set_up (void* fixture) {
    try {
        root = DirUtils.make_tmp ("esp-XXXXXX");
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void remove_tree (string path) {
    if (FileUtils.test (path, FileTest.IS_DIR)) {
        try {
            var dir = Dir.open (path);
            unowned string? name;
            while ((name = dir.read_name ()) != null) {
                remove_tree (Path.build_filename (path, name));
            }
        } catch (Error e) {
            error ("%s", e.message);
        }
    }

    assert_cmpint (FileUtils.remove (path), CompareOperator.EQ, 0);
}

private void tear_down (void* fixture) {
    remove_tree (root);
}

private void efi_partition (string[] files) {
    try {
        foreach (unowned string file in files) {
            var path = Path.build_filename (root, file);
            assert_cmpint (DirUtils.create_with_parents (Path.get_dirname (path), 0700), CompareOperator.EQ, 0);
            FileUtils.set_contents (path, "");
        }
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void test_finds_windows_and_linux () {
    efi_partition ({
        InstallerDaemon.DualBoot.WINDOWS_LOADER,
        "EFI/ubuntu/grubx64.efi",
        "EFI/ubuntu/shimx64.efi",
        "EFI/Pop_OS/grubx64.efi",
        "EFI/fedora/shimx64.efi",
        "EFI/unknown/grubx64.efi"
    });

    var systems = InstallerDaemon.DualBoot.find_systems (root, "ABCD-1234", false);
    assert_cmpint (systems.length, CompareOperator.EQ, 4);
    assert_cmpstr (systems[0].name, CompareOperator.EQ, "Windows");
    assert_cmpstr (systems[0].loader, CompareOperator.EQ, "/EFI/Microsoft/Boot/bootmgfw.efi");
    assert_cmpstr (systems[1].name, CompareOperator.EQ, "Fedora");
    // Underscores are marked so menu_config turns them into spaces
    assert_cmpstr (systems[2].name, CompareOperator.EQ, "Pop!_OS");
    // One entry for each system, through shim where there is one
    assert_cmpstr (systems[3].name, CompareOperator.EQ, "Ubuntu");
    assert_cmpstr (systems[3].loader, CompareOperator.EQ, "/EFI/ubuntu/shimx64.efi");
    assert_cmpstr (systems[3].filesystem_uuid, CompareOperator.EQ, "ABCD-1234");

    // On the partition Oculus Desktop was installed to, EFI/fedora is Oculus Desktop
    var ours = InstallerDaemon.DualBoot.find_systems (root, "ABCD-1234", true);
    assert_cmpint (ours.length, CompareOperator.EQ, 3);
    foreach (unowned var system in ours) {
        assert_cmpstr (system.name, CompareOperator.NE, "Fedora");
    }
}

private void test_empty_partition () {
    assert_cmpint (InstallerDaemon.DualBoot.find_systems (root, "ABCD-1234", false).length, CompareOperator.EQ, 0);
}

private void test_menu_config () {
    InstallerDaemon.DualBoot.System[] systems = {
        { "Pop!_OS", "ABCD-1234", "/EFI/Pop_OS/grubx64.efi" },
        // The UUID is read off the disk and ends up in a boot loader script
        { "Evil", "1; reboot", "/EFI/evil/grubx64.efi" }
    };
    var config = InstallerDaemon.DualBoot.menu_config (systems);
    assert_true ("set timeout_style=menu" in config);
    assert_true ("menuentry 'Pop OS' {" in config);
    assert_true ("search --no-floppy --fs-uuid --set=root ABCD-1234\n" in config);
    assert_true ("chainloader /EFI/Pop_OS/grubx64.efi" in config);
    assert_false ("reboot" in config);
    assert_false ("Evil" in config);
}

public static int main (string[] args) {
    Test.init (ref args);
    var suite = new TestSuite ("dual-boot");
    suite.add (new TestCase ("find", set_up, (fixture) => test_finds_windows_and_linux (), tear_down));
    suite.add (new TestCase ("empty", set_up, (fixture) => test_empty_partition (), tear_down));
    TestSuite.get_root ().add_suite ((owned) suite);
    Test.add_func ("/dual-boot/menu", test_menu_config);
    return Test.run ();
}
