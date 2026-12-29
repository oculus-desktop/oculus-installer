# Hand maintained (scripts/gen-specs.py skips it, see EXPLICIT there): explicit %files, no catch-all globs.

Name:           oculus-installer
Version:        27.0
Release:        %autorelease -b 17
Summary:        Oculus Desktop installer (bootc backend)
License:        GPL-3.0-or-later
URL:            https://github.com/oculus-desktop/oculus-installer
# This spec lives in the source repository; the archive is "git archive" of the released commit
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  dbus-daemon
BuildRequires:  meson
BuildRequires:  gcc
BuildRequires:  vala
BuildRequires:  gettext
BuildRequires:  desktop-file-utils
BuildRequires:  libappstream-glib
BuildRequires:  iso-codes-devel
BuildRequires:  systemd-rpm-macros
BuildRequires:  pkgconfig(cairo)
BuildRequires:  pkgconfig(gee-0.8)
BuildRequires:  pkgconfig(gio-2.0)
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  pkgconfig(gobject-2.0)
BuildRequires:  pkgconfig(granite-9)
BuildRequires:  pkgconfig(gtk4)
BuildRequires:  pkgconfig(gtk4-wayland)
BuildRequires:  pkgconfig(json-glib-1.0)
BuildRequires:  pkgconfig(libnm)
BuildRequires:  pkgconfig(libadwaita-1)
BuildRequires:  pkgconfig(pangocairo)
BuildRequires:  pkgconfig(pantheon-wayland-1)
BuildRequires:  pkgconfig(pwquality)
BuildRequires:  pkgconfig(orbylissettings)
BuildRequires:  pkgconfig(systemd)
BuildRequires:  pkgconfig(xkbregistry)

# Runs on the Live ISO only: it wipes disks and deploys the offline os-image with bootc
Requires:       podman
Requires:       cryptsetup
Requires:       util-linux
Requires:       attr
Requires:       udisks2
Requires:       gdisk
Requires:       parted
Requires:       dosfstools
Requires:       e2fsprogs
Requires:       btrfs-progs
Requires:       xfsprogs
# The partition editor, and the drive type icons. The tools it recommends are needed on the installer medium,
# which skips weak dependencies.
Requires:       oculus-settings-disks
Requires:       exfatprogs
Requires:       ntfsprogs
Requires:       polkit
Requires:       gnome-session
Requires:       oculus-gala
Requires:       oculus-pantheon-wayland

%description
Step by step installer for Oculus Desktop, which originated at elementary OS
and is now maintained by Oculus. The distinst backend is replaced by a bootc
backend: it partitions the target disk (optionally LUKS2 encrypted) and runs
bootc install to-filesystem from the offline os-image embedded in the Live ISO.

%prep
%autosetup

%build
%meson
%meson_build

%check
%meson_test

%install
%meson_install
%find_lang com.oculusdesktop.installer

%post
%systemd_post com.oculusdesktop.InstallerDaemon.service
%systemd_user_post com.oculusdesktop.installer.service com.oculusdesktop.installer.target

%preun
%systemd_preun com.oculusdesktop.InstallerDaemon.service
%systemd_user_preun com.oculusdesktop.installer.service com.oculusdesktop.installer.target

%postun
%systemd_postun com.oculusdesktop.InstallerDaemon.service
%systemd_user_postun com.oculusdesktop.installer.service com.oculusdesktop.installer.target

%files -f com.oculusdesktop.installer.lang
%license COPYING
%doc README.md
%{_bindir}/com.oculusdesktop.installer
%{_bindir}/com.oculusdesktop.installer-daemon
%{_sysconfdir}/xdg/autostart/org.gnome.SettingsDaemon.MediaKeys-installer.desktop
%{_sysconfdir}/xdg/autostart/org.gnome.SettingsDaemon.Power-installer.desktop
%{_sysconfdir}/xdg/autostart/org.gnome.SettingsDaemon.XSettings-installer.desktop
%{_unitdir}/com.oculusdesktop.InstallerDaemon.service
%{_userunitdir}/gnome-session@installer.target.d/session.conf
%{_userunitdir}/com.oculusdesktop.installer.compositor@wayland.service
%{_userunitdir}/com.oculusdesktop.installer.service
%{_userunitdir}/com.oculusdesktop.installer.target
%{_datadir}/applications/com.oculusdesktop.installer.desktop
%{_datadir}/dbus-1/system.d/com.oculusdesktop.InstallerDaemon.conf
%{_datadir}/glib-2.0/schemas/installer-default-settings.gschema.override
%{_datadir}/gnome-session/sessions/installer.session
%{_datadir}/icons/hicolor/16x16/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/16x16@2/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/24x24/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/24x24@2/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/32x32/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/32x32@2/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/48x48/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/48x48@2/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/64x64/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/64x64@2/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/128x128/apps/com.oculusdesktop.installer.svg
%{_datadir}/icons/hicolor/128x128@2/apps/com.oculusdesktop.installer.svg
%{_datadir}/metainfo/com.oculusdesktop.installer.metainfo.xml
%{_datadir}/polkit-1/actions/com.oculusdesktop.installer.policy
%{_datadir}/wayland-sessions/installer.desktop

%changelog
%autochangelog
