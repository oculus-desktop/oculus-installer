/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

private string efi_partition (string[] files) {
    try {
        var root = DirUtils.make_tmp ("esp-XXXXXX");
        foreach (unowned string file in files) {
            var path = Path.build_filename (root, file);
            assert_cmpint (DirUtils.create_with_parents (Path.get_dirname (path), 0700), CompareOperator.EQ, 0);
            FileUtils.set_contents (path, "");
        }

        return root;
    } catch (Error e) {
        error ("%s", e.message);
    }
}

private void test_finds_windows_and_linux () {
    var root = efi_partition ({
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
    var root = efi_partition ({});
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
    Test.add_func ("/dual-boot/find", test_finds_windows_and_linux);
    Test.add_func ("/dual-boot/empty", test_empty_partition);
    Test.add_func ("/dual-boot/menu", test_menu_config);
    return Test.run ();
}
