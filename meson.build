project(
    'com.oculusdesktop.installer',
    'vala', 'c',
    meson_version : '>= 0.56.0',
    version: '27.0'
)

add_global_arguments('-DGETTEXT_PACKAGE="' + meson.project_name() + '"', language:'c')
add_project_arguments(['--vapidir', join_paths(meson.current_source_dir(), 'vapi')],
                      language: 'vala')

gnome = import('gnome')
i18n = import('i18n')

glib_dep = dependency('glib-2.0', version: '>=2.74')
gobject_dep = dependency('gobject-2.0')
gtk_dep = dependency('gtk4', version: '>=4.14') # Gtk.Accessible.announce
gtk_wayland_dep = dependency('gtk4-wayland')
cairo_dep = dependency('cairo')
pangocairo_dep = dependency('pangocairo')
m_dep = meson.get_compiler('c').find_library('m', required: false)
gee_dep = dependency('gee-0.8')
gio_dep = dependency('gio-2.0')
granite_dep = dependency('granite-9', version: '>=9.0.0')
adw_dep = dependency('libadwaita-1', version: '>=1.4.0')
json_glib_dep = dependency('json-glib-1.0')
libnm_dep = dependency('libnm')
xkbregistry_dep = dependency('xkbregistry')
pwquality_dep = dependency('pwquality')
pantheon_wayland_dep = dependency('pantheon-wayland-1')
systemd_dep = dependency('systemd')
switchboard_dep = dependency('orbylissettings')

asresources = gnome.compile_resources(
    'as-resources', 'data/' + meson.project_name() + '.gresource.xml',
    source_dir: 'data',
    c_name: 'as'
)

subdir('po')
subdir('common')
subdir('daemon')
subdir('src')
subdir('session')
subdir('data')
subdir('test')

# The application and its daemon together, over a private bus with fake services and fake partitioning programs.
# Declared here because it builds sources of both.
installer_tests = executable(
    'installer-test',
    src_files,
    common_files,
    files(
        'daemon/BootcBackend.vala',
        'daemon/RecoveryKey.vala',
        'daemon/DualBoot.vala',
        'test/Support.vala',
        'test/BackendTest.vala',
        'test/GuiTest.vala',
    ),
    config_file,
    daemon_config_file,
    asresources,
    dependencies: gui_dependencies + daemon_dependencies,
    build_by_default: false,
)

test('Daemon against fake disks', installer_tests, args: ['backend'], timeout: 180)
test('Wizard against the daemon', installer_tests, args: ['gui'], timeout: 180)
