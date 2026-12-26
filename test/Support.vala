/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/*
 * Runs the installer and its daemon in a world of their own: a private bus that stands in for the session and the
 * system bus, fake services on it, a temporary directory in place of the machine, and a PATH that holds only fake
 * programs, so that no partitioning, mounting or formatting program of the real system can ever be run.
 *
 * Usage: installer-test GROUP
 */
namespace InstallerTests {
    public string root;

    public delegate bool Check ();

    public string path_in (string name) {
        return Path.build_filename (root, name);
    }

    public void put (string path, string contents, int mode = 0644) {
        DirUtils.create_with_parents (Path.get_dirname (path), 0755);
        try {
            FileUtils.set_contents (path, contents);
        } catch (FileError e) {
            error (e.message);
        }
        FileUtils.chmod (path, mode);
    }

    public string slurp (string path) {
        try {
            string contents;
            FileUtils.get_contents (path, out contents);
            return contents;
        } catch (FileError e) {
            return "";
        }
    }

    /* The command lines of the fake programs that ran */
    public string calls () {
        return slurp (path_in ("calls"));
    }

    public void behave (string program, string script) {
        put (path_in ("script/" + program), script + "\n");
    }

    public void wait_until (Check check, string what, uint seconds = 20) {
        var deadline = get_monotonic_time () + seconds * TimeSpan.SECOND;
        while (!check ()) {
            if (get_monotonic_time () > deadline) {
                error ("Timed out waiting for %s\n%s", what, calls ());
            }

            if (!MainContext.default ().iteration (false)) {
                Thread.usleep (2000);
            }
        }
    }

    public void run_for (uint milliseconds) {
        var deadline = get_monotonic_time () + milliseconds * TimeSpan.MILLISECOND;
        wait_until (() => get_monotonic_time () > deadline, "time to pass", milliseconds / 1000 + 5);
    }

    /* A bus connection served by a thread of its own, so that calls that block the caller are still answered */
    public class Service {
        public DBusConnection connection;
        private MainContext context = new MainContext ();
        private MainLoop loop;
        private Thread<void*> thread;

        public Service () {
            loop = new MainLoop (context);
            thread = new Thread<void*> ("service", () => {
                context.push_thread_default ();
                loop.run ();
                return null;
            });
            run (() => {
                try {
                    connection = new DBusConnection.for_address_sync (
                        Environment.get_variable ("DBUS_SYSTEM_BUS_ADDRESS"),
                        DBusConnectionFlags.AUTHENTICATION_CLIENT | DBusConnectionFlags.MESSAGE_BUS_CONNECTION
                    );
                } catch (Error e) {
                    error (e.message);
                }
            });
        }

        public delegate void Action ();

        /* Runs on the service's thread and waits for it to be done */
        public void run (Action action) {
            int done = 0;
            context.invoke (() => {
                action ();
                AtomicInt.set (ref done, 1);
                return Source.REMOVE;
            });
            while (AtomicInt.get (ref done) == 0) {
                Thread.usleep (1000);
            }
        }

        public void own (string name) {
            run (() => {
                try {
                    connection.call_sync (
                        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
                        new Variant ("(su)", name, 4), null, DBusCallFlags.NONE, -1
                    );
                } catch (Error e) {
                    error (e.message);
                }
            });
        }
    }

    public struct Subject {
        string kind;
        HashTable<string, Variant> details;
    }

    public struct Authorization {
        bool authorized;
        bool challenge;
        HashTable<string, string> details;
    }

    [DBus (name = "org.freedesktop.PolicyKit1.Authority")]
    public class FakePolkit : Object {
        public bool allow = true;
        public string asked = "";

        public Authorization check_authorization (Subject subject, string action_id, HashTable<string, string> details,
                                                  uint32 flags, string cancellation_id) throws Error {
            asked = action_id;
            return Authorization () {
                authorized = allow, challenge = false, details = new HashTable<string, string> (str_hash, str_equal)
            };
        }
    }

    [DBus (name = "org.freedesktop.login1.Manager")]
    public class FakeLogind : Object {
        public int reboots = 0;
        public int power_offs = 0;

        public void reboot (bool interactive) throws Error {
            reboots++;
        }

        public void power_off (bool interactive) throws Error {
            power_offs++;
        }
    }

    [DBus (name = "org.gnome.SessionManager")]
    public class FakeSession : Object {
        public int logout_type = -1;

        public void logout (uint type) throws Error {
            logout_type = (int) type;
        }
    }

    [DBus (name = "org.freedesktop.hostname1")]
    public class FakeHostname : Object {
        public string chassis { owned get; set; default = "laptop"; }
    }

    [DBus (name = "org.freedesktop.UPower")]
    public class FakeUPower : Object {
        public bool on_battery { get; set; default = true; }
    }

    // Kept for the life of the process: taking the bus down under open connections ends the process, so it is only
    // stopped once the tests are over
    private TestDBus bus;
    public FakePolkit polkit;
    public FakeLogind logind;
    public FakeSession session;
    public FakeUPower upower;
    public Service services;
    public Service backend_service;
    public InstallerDaemon.BootcBackend backend;

    private void start_services () {
        services = new Service ();
        polkit = new FakePolkit ();
        logind = new FakeLogind ();
        session = new FakeSession ();
        upower = new FakeUPower ();
        services.run (() => {
            try {
                services.connection.register_object ("/org/freedesktop/PolicyKit1/Authority", polkit);
                services.connection.register_object ("/org/freedesktop/login1", logind);
                services.connection.register_object ("/org/gnome/SessionManager", session);
                services.connection.register_object ("/org/freedesktop/hostname1", new FakeHostname ());
                services.connection.register_object ("/org/freedesktop/UPower", upower);
            } catch (IOError e) {
                error (e.message);
            }
        });
        string[] names = { "org.freedesktop.PolicyKit1", "org.freedesktop.login1", "org.gnome.SessionManager",
                           "org.freedesktop.hostname1", "org.freedesktop.UPower" };
        foreach (unowned var name in names) {
            services.own (name);
        }

        backend_service = new Service ();
        backend = new InstallerDaemon.BootcBackend ();
        backend_service.run (() => {
            try {
                backend_service.connection.register_object ("/com/oculusdesktop/InstallerDaemon", backend);
            } catch (IOError e) {
                error (e.message);
            }
        });
        backend_service.own ("com.oculusdesktop.InstallerDaemon");
    }

    private const string[] PROGRAMS = {
        "blockdev", "cryptsetup", "curl", "df", "espeak", "findmnt", "fstrim", "lsblk", "mkfs.btrfs", "mkfs.ext4",
        "mkfs.fat", "mkfs.xfs", "mkswap", "mount", "partprobe", "podman", "rm", "setfattr", "sfdisk", "sgdisk", "swapoff",
        "sync", "systemd-analyze", "systemd-cryptenroll", "udevadm", "umount", "wipefs"
    };

    private void install_fakes () {
        const string PROGRAM = """#!/bin/sh
PATH=/usr/bin:/bin
name=${0##*/}
printf '%s %s\n' "$name" "$*" >> "$FAKE/calls"
if [ -f "$FAKE/script/$name" ]; then . "$FAKE/script/$name"; fi
exit 0
""";
        foreach (unowned var program in PROGRAMS) {
            put (path_in ("bin/" + program), PROGRAM, 0755);
        }
    }

    /* Puts the fake programs back to their usual answers, and forgets what ran */
    public void reset_machine () {
        FileUtils.remove (path_in ("calls"));
        foreach (unowned var program in PROGRAMS) {
            FileUtils.remove (path_in ("script/" + program));
        }

        behave ("lsblk", """case "$*" in
    *--json*/dev/mapper/*) cat "$FAKE/mapper.json" ;;
    *--json*) cat "$FAKE/disks.json" ;;
    *PATH,PKNAME,PARTN,PARTTYPE*) cat "$FAKE/partn" ;;
    *PATH,PKNAME,UUID,PARTTYPE*) cat "$FAKE/uuids" ;;
    *"--output PKNAME"*) echo /dev/oculusmedium ;;
    *"--output PATH "*) printf '/dev/oculustest0\n/dev/oculustest0p1\n' ;;
esac""");
        behave ("findmnt", """case "$*" in
    *initramfs*) echo /dev/oculusmedium1 ;;
    *"SOURCE $FAKE/sysroot/boot/efi") echo /dev/oculustest0p1 ;;
    *"$FAKE/sysroot/boot/efi") echo AAAA-0001 ;;
    *"$FAKE/sysroot/boot") echo boot-uuid-1 ;;
    *) echo root-uuid-1 ;;
esac""");
        // What is "on" a fake partition appears in the directory it is mounted on
        behave ("mount", """eval dir=\${$#}
eval dev=\${$(($# - 1))}
case "$dir" in
    */oculus-os-probe-*|*/oculus-esp-*) [ -d "$FAKE/fs/${dev##*/}" ] && cp -a "$FAKE/fs/${dev##*/}/." "$dir/" ;;
esac""");
        behave ("umount", """eval dir=\${$#}
case "$dir" in
    */oculus-os-probe-*|*/oculus-esp-*) find "$dir" -mindepth 1 -delete ;;
esac""");
        behave ("rm", """eval dir=\${$#}
case "$dir" in "$FAKE"/*) command rm -rf "$dir" ;; *) exit 1 ;; esac""");
        behave ("cryptsetup", """case "$1" in
    luksUUID) echo 11111111-2222-3333-4444-555555555555 ;;
    token|luksAddKey) cat > /dev/null ;;
    luksFormat|open) case "$*" in *--key-file=-*) cat >> "$FAKE/passwords"; echo >> "$FAKE/passwords" ;; esac ;;
esac""");
        behave ("blockdev", "echo 64000000000");
        behave ("df", "echo Avail; echo 1234");
        // Deploying creates the deployment the daemon then configures
        behave ("podman", """case "$1" in
    pull) echo "Trying to pull"; echo; echo "Copying layers" ;;
    run)
        mkdir -p "$FAKE/sysroot/ostree/deploy/default/deploy/abc123.0/etc" "$FAKE/sysroot/boot/grub2"
        echo "Importing"; echo "Deploying container image"; echo "Installing bootloader"; echo "done" ;;
esac""");

        FileUtils.remove (path_in ("passwords"));
        remove_tree (File.new_for_path (path_in ("sysroot")));
        DirUtils.create (path_in ("sysroot"), 0700);
        put (path_in ("disks.json"), DISKS);
        put (path_in ("mapper.json"), """{"blockdevices":[{"name":"data","size":1048576,"log-sec":512,"fstype":"ext4"}]}""");
        put (path_in ("partn"), """PATH="/dev/oculustest0p1" PKNAME="/dev/oculustest0" PARTN="1" PARTTYPE="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
PATH="/dev/oculustest0p5" PKNAME="/dev/oculustest0" PARTN="5" PARTTYPE="C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
""");
        put (path_in ("uuids"), """PATH="/dev/oculustest1p1" PKNAME="/dev/oculustest1" UUID="BBBB-0002" PARTTYPE="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
PATH="/dev/oculusmedium1" PKNAME="/dev/oculusmedium" UUID="CCCC-0003" PARTTYPE="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
PATH="/dev/oculustest0p2" PKNAME="/dev/oculustest0" UUID="DDDD" PARTTYPE="0fc63daf-8483-4772-8e79-3d69d8477de4"
""");
        put (path_in ("fs/oculustest1p1/EFI/Microsoft/Boot/bootmgfw.efi"), "windows");
        polkit.allow = true;
    }

    /* A blank 100 GB disk, one with other systems, and one too small to install to */
    public const string DISKS = """{"blockdevices":[
 {"name":"oculustest0","path":"/dev/oculustest0","type":"disk","size":100000000000,"model":"Test Disk","tran":"nvme","log-sec":512,
  "children":[
   {"name":"oculustest0p1","path":"/dev/oculustest0p1","type":"part","size":536870912,"fstype":"vfat","start":2048,"log-sec":512},
   {"name":"oculustest0p2","path":"/dev/oculustest0p2","type":"part","size":30000000000,"fstype":"ext4","start":1050624,"log-sec":512},
   {"name":"oculustest0p3","path":"/dev/oculustest0p3","type":"part","size":30000000000,"fstype":"btrfs","start":61050624,"log-sec":512},
   {"name":"oculustest0p4","path":"/dev/oculustest0p4","type":"part","size":1000000000,"fstype":"ntfs","start":121050624,"log-sec":512},
   {"name":"oculustest0p6","path":"/dev/oculustest0p6","type":"part","size":1000000000,"fstype":"xfs","start":131050624,"log-sec":512},
   {"name":"oculustest0p7","path":"/dev/null","type":"part","size":1000000000,"fstype":"crypto_LUKS","start":141050624,"log-sec":512}
  ]},
 {"name":"oculustest1","path":"/dev/oculustest1","type":"disk","size":100000000000,"model":"USB Stick","tran":"usb","rm":true,"log-sec":512},
 {"name":"oculustest2","path":"/dev/oculustest2","type":"disk","size":8000000000,"model":"Small Card","tran":"mmc","rm":true,"log-sec":512}
]}""";

    /* Every case starts on a machine nothing has happened to yet */
    private void set_up_machine () {
        DirUtils.create (path_in ("firmware"), 0700);
        reset_machine ();
    }

    /* Takes away what a case put on the machine or changed in the daemon */
    private void tear_down_machine () {
        InstallerDaemon.BootcBackend.REQUIRED_FREE_MIB = 1;
        string[] leftovers = { "fs", "keymaps/de.map.gz", "keymaps/de-nodeadkeys.map.gz", "policy.json", "imgref",
                               "secureboot", "locale.conf", "keys", "run", "go" };
        foreach (unowned var leftover in leftovers) {
            var file = File.new_for_path (path_in (leftover));
            if (file.query_exists ()) {
                remove_tree (file);
            }
        }
    }

    private void isolate () {
        try {
            root = DirUtils.make_tmp ("installer-test-XXXXXX");
        } catch (FileError e) {
            error (e.message);
        }

        string[] folders = { "home", "config", "data", "cache", "sysroot", "bin", "firmware", "keymaps", "tmp" };
        foreach (unowned var folder in folders) {
            DirUtils.create_with_parents (path_in (folder), 0700);
        }

        Environment.set_variable ("FAKE", root, true);
        Environment.set_variable ("HOME", path_in ("home"), true);
        Environment.set_variable ("XDG_CONFIG_HOME", path_in ("config"), true);
        Environment.set_variable ("XDG_DATA_HOME", path_in ("data"), true);
        Environment.set_variable ("XDG_CACHE_HOME", path_in ("cache"), true);
        Environment.set_variable ("TMPDIR", path_in ("tmp"), true);
        Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
        Environment.set_variable ("GNOTIFICATION_BACKEND", "freedesktop", true);
        Environment.set_variable ("LANG", "C.UTF-8", true);
        install_fakes ();
    }

    /* Points the daemon and the application at the temporary directory */
    private void redirect () {
        // Initialising a class sets its static variables, so do that before giving them other values
        typeof (InstallerDaemon.BootcBackend).class_ref ();
        InstallerDaemon.BootcBackend.SYSROOT = path_in ("sysroot");
        InstallerDaemon.BootcBackend.EFI_FIRMWARE_DIR = path_in ("firmware");
        InstallerDaemon.BootcBackend.CONTAINERS_DIR = path_in ("containers");
        InstallerDaemon.BootcBackend.LOCALE_CONF = path_in ("locale.conf");
        InstallerDaemon.BootcBackend.KEYMAPS_DIR = path_in ("keymaps");
        InstallerDaemon.BootcBackend.WORDLIST = path_in ("wordlist");
        InstallerDaemon.BootcBackend.SIGNATURE_POLICY = path_in ("policy.json");
        InstallerDaemon.BootcBackend.IMGREF_FILE = path_in ("imgref");
        InstallerDaemon.BootcBackend.DEMO_MODE_FILE = path_in ("run/demo-mode");
        InstallerDaemon.BootcBackend.SECURE_BOOT_VAR = path_in ("secureboot");
        InstallerDaemon.BootcBackend.KEY_DIR = path_in ("keys");
        InstallerDaemon.BootcBackend.REQUIRED_FREE_MIB = 1;
        Utils.machine_id_path = path_in ("machine-id");

        put (path_in ("machine-id"), "0123456789abcdef\n");
        var words = new StringBuilder ();
        for (int i = 0; i < 7776; i++) {
            words.append_printf ("%d\tword%d\n", i, i);
        }
        put (path_in ("wordlist"), words.str);
    }

    private void remove_tree (File file) {
        try {
            if (file.query_file_type (FileQueryInfoFlags.NOFOLLOW_SYMLINKS) == FileType.DIRECTORY) {
                var children = file.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
                FileInfo? info;
                while ((info = children.next_file ()) != null) {
                    remove_tree (file.get_child (info.get_name ()));
                }
            }
            file.delete ();
        } catch (Error e) {
            debug ("Leaving %s: %s", file.get_path (), e.message);
        }
    }

    public static int main (string[] args) {
        var group = args[1];
        if (group == "gui" && Environment.get_variable ("DISPLAY") == null && Environment.get_variable ("WAYLAND_DISPLAY") == null) {
            print ("No display: skipping\n");
            return 77;
        }

        // The private bus needs it, and a package build may not have it
        if (Environment.find_program_in_path ("dbus-daemon") == null) {
            print ("No dbus-daemon: skipping\n");
            return 77;
        }

        if (group == "gui") {
            var schemas = SettingsSchemaSource.get_default ();
            if (schemas == null || schemas.lookup ("org.gnome.settings-daemon.plugins.media-keys", true) == null
                || schemas.lookup ("org.gnome.desktop.input-sources", true) == null) {
                print ("No desktop settings schemas: skipping\n");
                return 77;
            }
        }

        isolate ();

        var saved_display = Environment.get_variable ("DISPLAY");
        var saved_wayland_display = Environment.get_variable ("WAYLAND_DISPLAY");
        bus = new TestDBus (TestDBusFlags.NONE);
        bus.up ();
        // Never the real system bus
        Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);
        if (saved_display != null) {
            Environment.set_variable ("DISPLAY", saved_display, true);
        }
        if (saved_wayland_display != null) {
            Environment.set_variable ("WAYLAND_DISPLAY", saved_wayland_display, true);
        }

        // From here on only the fake programs can be found
        Environment.set_variable ("PATH", path_in ("bin"), true);

        string[] test_args = { args[0] };
        unowned string[] remaining = test_args;
        Test.init (ref remaining);
        // Warnings and criticals are what several failure paths do; only errors abort
        Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR);

        redirect ();
        start_services ();
        reset_machine ();

        if (group == "gui") {
            Gtk.init ();
            add_gui_tests ();
        } else {
            add_backend_tests ();
        }

        var status = Test.run ();
        // down() waits for the daemon's bus connections to go, which they never do; stop() only ends the bus
        bus.stop ();
        remove_tree (File.new_for_path (root));
        return status;
    }
}
