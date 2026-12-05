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
