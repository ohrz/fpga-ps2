#!/bin/bash
# Package Ubuntu 24.04 console RootFS
#
# Called by FLOW=rootfs make package in firmware/build/<platform>:
# removes the build helpers and writes ubuntu24.04-console-rootfs.tgz.

set -euo pipefail

targetdir=ubuntu24.04-console-rootfs

if [ ! -d "$targetdir" ]; then
    echo "ERROR: $PWD/$targetdir missing, run FLOW=rootfs make build first" >&2
    exit 1
fi

# left mounted by an interrupted build
for m in dev/pts proc sys; do
    if mountpoint -q "$targetdir/$m"; then
        sudo umount "$targetdir/$m"
    fi
done

sudo rm -f "$targetdir/usr/bin/qemu-arm-static" "$targetdir/usr/bin/qemu-aarch64-static"
sudo rm -f "$targetdir/build-ubuntu24.04-console-rootfs.sh"
if [ -f "$targetdir/dpkg-console-list.txt" ]; then
    sudo mv "$targetdir/dpkg-console-list.txt" ubuntu24.04-console-dpkg-list.txt
fi

# Build ubuntu24.04-console-rootfs.tgz
cd "$targetdir"
sudo tar cfz ../ubuntu24.04-console-rootfs.tgz *
cd ..
echo "RootFS package $PWD/ubuntu24.04-console-rootfs.tgz"
