#!/bin/bash
# Create Ubuntu 24.04 console RootFS
#
# Called by FLOW=rootfs make build in firmware/build/<platform>, which provides
# platform.sh (PLATFORM, ROOTFS_ARCH, ...), hostname, build-ubuntu24.04-console-rootfs.sh, debian/, software/, pl/, optional hdmi-rx/.
#   1. debootstrap (first stage) + qemu-user-static
#   2. build-ubuntu24.04-console-rootfs.sh in the chroot (no questions)
#   3. passwords of root and fpga: ROOTFS_PASSWORD (FLOW=rootfs default: fpga) or one prompt at the start
# proc, dev/pts (and sys, mounted by the debootstrap second stage) are unmounted on every exit.
#
# Requirements
# $ sudo apt install qemu-user-static debootstrap binfmt-support

set -euo pipefail

source ./platform.sh

targetdir=ubuntu24.04-console-rootfs
distro=noble

# architecture from the board profile (ROOTFS_ARCH in platform.sh, written by FLOW=rootfs)
arch=${ROOTFS_ARCH:?ROOTFS_ARCH missing in platform.sh (FLOW=rootfs make build writes it)}
case "$arch" in
    arm64)  qemu="qemu-aarch64-static" ;;
    armhf)  qemu="qemu-arm-static" ;;
    *)  echo "ERROR: unknown ROOTFS_ARCH '$arch' (arm64 or armhf)" >&2; exit 1 ;;
esac
echo "$PLATFORM ($arch) .............. detected"

if [ -e "$targetdir" ]; then
    echo "ERROR: $PWD/$targetdir exists, remove it first: PLATFORM=$PLATFORM FLOW=rootfs make clean" >&2
    exit 1
fi

# password of root and fpga, asked before the long build
if [ -z "${ROOTFS_PASSWORD:-}" ]; then
    read -r -s -p "Password for root and fpga in the rootfs: " ROOTFS_PASSWORD || { echo; echo "ERROR: no password (set ROOTFS_PASSWORD)" >&2; exit 1; }
    echo
    read -r -s -p "Repeat the password: " password2 || { echo; echo "ERROR: no password" >&2; exit 1; }
    echo
    [ "$ROOTFS_PASSWORD" = "$password2" ] || { echo "ERROR: the passwords differ" >&2; exit 1; }
fi
[ -n "$ROOTFS_PASSWORD" ] || { echo "ERROR: empty password" >&2; exit 1; }

cleanup() {
    for m in dev/pts proc sys; do
        if mountpoint -q "$targetdir/$m"; then
            sudo umount "$targetdir/$m"
        fi
    done
}
trap cleanup EXIT

# Create ubuntu rootFS-directory, setup bootstrap
mkdir "$targetdir"
sudo debootstrap --arch=$arch --foreign $distro "$targetdir"
sudo cp /usr/bin/$qemu "$targetdir/usr/bin"
sudo cp /etc/resolv.conf "$targetdir/etc"

# hostname, helper variables, build script, kernel packages, software, PL files
sudo mv hostname platform.sh build-ubuntu24.04-console-rootfs.sh debian software pl "$targetdir"/
# HDMI input setup, only staged for boards with sw/hdmi/hdmi-rx.conf
if [ -d hdmi-rx ]; then sudo mv hdmi-rx "$targetdir"/; fi

sudo mount -t proc proc "$targetdir/proc"
sudo mount -t devpts devpts -o gid=5,mode=620 "$targetdir/dev/pts"

# second stage, packages, users (runs in the chroot, no questions)
sudo chroot "$targetdir" /bin/bash /build-ubuntu24.04-console-rootfs.sh

# passwords (not stored in any file)
printf 'root:%s\nfpga:%s\n' "$ROOTFS_PASSWORD" "$ROOTFS_PASSWORD" | sudo chroot "$targetdir" chpasswd

echo "RootFS $PWD/$targetdir done, next: FLOW=rootfs make package"
