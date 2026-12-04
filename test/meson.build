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
