vala_files = [
    'Daemon.vala',
    'BootcBackend.vala',
    'RecoveryKey.vala',
    'DualBoot.vala',
    common_files
]

daemon_dependencies = [
    gee_dep,
    glib_dep,
    gio_dep,
    gobject_dep,
    json_glib_dep,
    meson.get_compiler('vala').find_library('posix'),
]

daemon_config = configuration_data()
daemon_config.set_quoted('TARGET_IMGREF', get_option('target_imgref'))
daemon_config_file = configure_file(
    input: 'Config.vala.in',
    output: 'DaemonConfig.vala',
    configuration: daemon_config
)

systemdunitdir = systemd_dep.get_pkgconfig_variable('systemdsystemunitdir')

install_data(
    'com.oculusdesktop.InstallerDaemon.service',
    install_dir: systemdunitdir
)

install_data('com.oculusdesktop.InstallerDaemon.conf', install_dir : get_option('datadir') / 'dbus-1' / 'system.d')

executable(meson.project_name() + '-daemon', vala_files, daemon_config_file,
           dependencies : daemon_dependencies,
           install: true)
