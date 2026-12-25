hostname_validator_test = executable(
    'HostnameValidatorTest',
    'HostnameValidatorTest.vala',
    meson.project_source_root() / 'src' / 'HostnameValidator.vala',
    dependencies: glib_dep,
    install: false
)

test('HostnameValidator Test', hostname_validator_test)

lsblk_parser_test = executable(
    'LsblkParserTest',
    'LsblkParserTest.vala',
    meson.project_source_root() / 'common' / 'DBusStructures.vala',
    meson.project_source_root() / 'common' / 'LsblkParser.vala',
    dependencies: [glib_dep, gobject_dep, json_glib_dep],
    install: false
)

test('Lsblk parser test', lsblk_parser_test)

os_release_test = executable(
    'OsReleaseTest',
    'OsReleaseTest.vala',
    meson.project_source_root() / 'common' / 'OsRelease.vala',
    dependencies: [glib_dep, gobject_dep],
    install: false
)

test('OS release detection test', os_release_test)

splash_sources = files(
    meson.project_source_root() / 'src' / 'Splash' / 'RibbonGeometry.vala',
    meson.project_source_root() / 'src' / 'Splash' / 'SplashTimeline.vala',
)
splash_painter = files(meson.project_source_root() / 'src' / 'Splash' / 'SplashPainter.vala')

splash_geometry_test = executable(
    'SplashGeometryTest',
    'SplashGeometryTest.vala',
    splash_sources,
    dependencies: [glib_dep, gobject_dep, m_dep],
    install: false
)

test('Splash geometry test', splash_geometry_test)

splash_render = executable(
    'SplashRender',
    'SplashRender.vala',
    splash_sources,
    splash_painter,
    dependencies: [glib_dep, gobject_dep, cairo_dep, pangocairo_dep, m_dep],
    install: false
)

test('Splash render test', splash_render)

recovery_key_test = executable(
    'RecoveryKeyTest',
    'RecoveryKeyTest.vala',
    meson.project_source_root() / 'daemon' / 'RecoveryKey.vala',
    dependencies: [glib_dep, gobject_dep, gio_dep],
    build_by_default: false
)

test('Recovery key test', recovery_key_test)

dual_boot_test = executable(
    'DualBootTest',
    'DualBootTest.vala',
    meson.project_source_root() / 'daemon' / 'DualBoot.vala',
    dependencies: [glib_dep, gobject_dep],
    build_by_default: false
)

test('Dual boot test', dual_boot_test)

test('Headless backend self test', installer_exe, args: ['--self-test'])

test('Smoke test in --test mode', find_program('smoke.sh'),
    args: [installer_exe],
    env: ['GSETTINGS_BACKEND=memory'],
    timeout: 60,
    is_parallel: false
)
