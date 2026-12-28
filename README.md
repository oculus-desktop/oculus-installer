# Oculus Installer

Installer for [Oculus Desktop](https://oculusdesktop.com/), which originated as
[elementary/installer](https://github.com/elementary/installer), has been heavily modified and is now maintained by Oculus. The `distinst` backend was replaced
with a Fedora `bootc` backend: the wizard partitions the target disk (optionally LUKS2 encrypted) and runs
`bootc install to-filesystem` from the offline image embedded in the Live ISO. The installed system tracks
`ghcr.io/oculus-desktop/os-image:latest`; users are created on first boot by `oculus-initial-setup`.

Changes are kept downstream; elementary does not accept AI-assisted patches.

## Layout of an installed disk

| Partition | Size | Filesystem | Mount |
|---|---|---|---|
| EFI System Partition | 512 MiB | FAT32 | `/mnt/sysroot/boot/efi` |
| `/boot` | 1 GiB | ext4 | `/mnt/sysroot/boot` |
| root | rest | btrfs, optionally inside LUKS2 | `/mnt/sysroot` |

While installing, the image is downloaded into `.oculus-scratch` on the new root filesystem and the directory is
deleted after deployment (the pull peaks at about 13.7 GiB; the deployed system takes about 9.5 GiB). The root
partition must be at least 28 GiB, with 24 GiB free when the download starts. Custom layouts have the same root
requirement; a swap partition is not needed.

With encryption, the root is unlocked by a passphrase, or automatically by the computer's TPM 2.0 (offered only
with Secure Boot on, automatic layout only). The TPM choice shows a recovery key after installing. It protects a
drive that is removed or discarded, not a computer that is stolen whole.

## Building and testing (Fedora 45)

    dnf install meson ninja-build vala gettext desktop-file-utils gtk4-devel libgee-devel granite-7-devel \
        libadwaita-devel json-glib-devel libxkbcommon-devel libpwquality-devel pantheon-wayland-devel \
        systemd-devel libX11-devel iso-codes-devel
    meson setup build --prefix=/usr
    ninja -C build test

`granite-7` and `pantheon-wayland` come from the Oculus `pantheon-repo`.

    build/src/com.oculusdesktop.installer --self-test   # headless backend self test
    build/src/com.oculusdesktop.installer --test        # non-destructive GUI mode

Listing drives and installing needs the `com.oculusdesktop.installer-daemon` D-Bus service (root, Live ISO only)
and the polkit action `com.oculusdesktop.installer.install`.

## Offline image

The backend looks for the system image at `/run/install/oculus-os-image` (meson option `source_path`):
a directory is used as a read-only additional containers-storage image store, a file is loaded as an
`oci-archive`. The image reference and update target is set by `target_imgref`.
