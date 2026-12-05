#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Install the HDMI bundle of a board on its SD card or the running board
#  File       : install-hdmi-bundle.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-10-18
# ----------------------------------------------------------------------------------
#  Description: install-hdmi-bundle.sh BOARD BOOT_DIR ROOTFS_DIR   SD card on the PC (root, both
#                                                                partitions mounted)
#               install-hdmi-bundle.sh BOARD --ssh USER@HOST     running board over SSH (sudo there;
#                                                                the boot partition at /mnt/boot)
#               Board-neutral; everything board-specific comes from
#               firmware/targets/BOARD/sw/hdmi/install.conf (sourced):
#                 DESIGN          design name (bitstream, boot menu entry)
#                 MENU_NOTE       text printed at the end (boot menu entry)
#                 BOOT_FILES      "<file>[:<name on the boot partition>]" ... (bitstream, DTB, kernel, uEnv.txt);
#                                 paths relative to firmware/build/BOARD/<version> or absolute
#                 BOOT_BACKUP     names on the boot partition kept as <name>.bak-hdmi before the first overwrite
#                 KERNEL_PACKAGES 1: install the kernel and header packages of kernel/ (dpkg -i on the board,
#                                 dpkg-deb -x + depmod on a card); 0: the card must already run that kernel
#                 MODULES_DIRS    directories whose *.ko go to /lib/modules/<release>/extra (+ depmod); $release
#                                 is the kernel release of kernel/kernel.release
#                 FIRMWARE_FILES  files for /lib/firmware
#                 OPT_DIR         directory of the test script on the board: the common hdmi-test.sh
#                                 (firmware/common/software/board/hdmi-rx) and OPT_FILES of sw/hdmi (hdmi-test.conf, ...)
#                 HDMI_RX_FILES   files for /opt/hdmi-rx next to hdmi_rx_setup.sh (hdmi-rx.conf, EDID); empty: no
#                                 hdmi-rx bundle
#                 SERVICES        service files installed to /etc/systemd/system and enabled (wants link)
#                 DROPINS         "<file>:<service>.d/<name>.conf" ...
#                 TARBALLS        tar.gz files unpacked into the root file system
#                 OPTIONAL_DESIGN, OPTIONAL_REQUIRES, OPTIONAL_BOOT_FILES, OPTIONAL_MODULES_DIRS,
#                 OPTIONAL_FIRMWARE_FILES, OPTIONAL_TARBALLS, OPTIONAL_OPT_FILES, OPTIONAL_SERVICES,
#                 OPTIONAL_NOTE   a second design installed only when OPTIONAL_REQUIRES all exist (the VCU design
#                                 of the ZCU106); OPTIONAL_OPT_FILES go to OPT_DIR
#                 stage_extra()   hook run on the PC after staging (e.g. build eth_ring.ko into "$stage")
#                 APPLY_EXTRA     shell text appended to the install step on the target ($boot, $rootfs, $stage)
#               Needs the outputs listed in the conf (see the board's sw/hdmi/README.md); VIVADO_VER
#               selects the build directory (default 2025.2).  Nothing is written anywhere else.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
usage() { sed -n 's/^#  Description: //p; s/^#               install-hdmi-bundle.sh/               install-hdmi-bundle.sh/p' "$0" | head -4 >&2; exit 1; }
[ $# -eq 3 ] || usage
board=$1
root=$(cd "$(dirname "$0")/../../.." && pwd)
VER=${VIVADO_VER:-2025.2}
b=$root/firmware/build/$board/$VER
here=$root/firmware/targets/$board/sw/hdmi
conf=$here/install.conf
[ -f "$conf" ] || { echo "no HDMI bundle for $board ($conf missing)" >&2; exit 1; }

abs() { case $1 in /*) echo "$1" ;; *) echo "$b/$1" ;; esac; }
need() { for f in "$@"; do [ -e "$(abs "$f")" ] || { echo "missing: $(abs "$f") (see $here/README.md)" >&2; exit 1; }; done; }

# the kernel of FLOW=kernel: its release names the module directory (the conf may use $release),
# its packages are installed with KERNEL_PACKAGES
need kernel/kernel.release
release=$(cat "$b/kernel/kernel.release")

# defaults, then the board's configuration
for v in DESIGN MENU_NOTE BOOT_FILES BOOT_BACKUP MODULES_DIRS FIRMWARE_FILES OPT_DIR OPT_FILES HDMI_RX_FILES SERVICES \
         DROPINS TARBALLS APPLY_EXTRA OPTIONAL_DESIGN OPTIONAL_REQUIRES OPTIONAL_BOOT_FILES OPTIONAL_MODULES_DIRS \
         OPTIONAL_FIRMWARE_FILES OPTIONAL_TARBALLS OPTIONAL_OPT_FILES OPTIONAL_SERVICES OPTIONAL_NOTE; do declare "$v="; done
KERNEL_PACKAGES=0
stage_extra() { :; }
# shellcheck source=/dev/null
. "$conf"

kdeb=; hdeb=
if [ "$KERNEL_PACKAGES" = 1 ]; then
  kdeb=$(ls -t "$b"/kernel/linux-image-*.deb 2>/dev/null | head -1 || true)
  hdeb=$(ls -t "$b"/kernel/linux-headers-*.deb 2>/dev/null | head -1 || true)
  [ -n "$kdeb" ] && [ -n "$hdeb" ] || { echo "missing: $b/kernel/linux-{image,headers}-*.deb (PLATFORM=$board FLOW=kernel make build)" >&2; exit 1; }
fi
for f in $BOOT_FILES; do need "${f%%:*}"; done
for d in $MODULES_DIRS; do ls "$(abs "$d")"/*.ko >/dev/null 2>&1 || { echo "no modules in $(abs "$d") for kernel $release" >&2; exit 1; }; done
need $FIRMWARE_FILES $TARBALLS
for f in $BOOT_FILES; do case ${f%%:*} in *uEnv.txt) grep -q "$DESIGN" "$(abs "${f%%:*}")" || { echo "$(abs "${f%%:*}") has no boot menu entry for $DESIGN (PLATFORM=$board FLOW=boot make copy)" >&2; exit 1; } ;; esac; done

# the optional second design: only when everything it needs exists
optional=0
if [ -n "$OPTIONAL_DESIGN" ]; then
  optional=1
  for f in $OPTIONAL_REQUIRES; do [ -e "$(abs "$f")" ] || optional=0; done
  if [ $optional = 1 ]; then
    for f in $OPTIONAL_BOOT_FILES; do need "${f%%:*}"; done
    for d in $OPTIONAL_MODULES_DIRS; do ls "$(abs "$d")"/*.ko >/dev/null 2>&1 || { echo "no modules in $(abs "$d") (optional design $OPTIONAL_DESIGN)" >&2; exit 1; }; done
    need $OPTIONAL_FIRMWARE_FILES $OPTIONAL_TARBALLS
  fi
fi

# staging directory: the same files and the same install step for the SD card and the board
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/boot" "$stage/modules" "$stage/firmware" "$stage/opt" "$stage/hdmi-rx" "$stage/services" "$stage/dropins" "$stage/tarballs"
stage_boot() { for f in "$@"; do src=$(abs "${f%%:*}"); dst=${f#*:}; [ "$dst" != "$f" ] || dst=$(basename "$src"); cp "$src" "$stage/boot/$dst"; done; }
stage_boot $BOOT_FILES
[ -z "$kdeb" ] || cp "$kdeb" "$hdeb" "$stage/"
for d in $MODULES_DIRS; do cp "$(abs "$d")"/*.ko "$stage/modules/"; done
for f in $FIRMWARE_FILES; do cp "$(abs "$f")" "$stage/firmware/"; done
[ -z "$OPT_DIR" ] || cp "$root/firmware/common/software/board/hdmi-rx/hdmi-test.sh" "$stage/opt/"
for f in $OPT_FILES; do cp "$here/$f" "$stage/opt/"; done
if [ -n "$HDMI_RX_FILES" ]; then
  cp "$root/firmware/common/software/board/hdmi-rx/hdmi_rx_setup.sh" "$root/firmware/common/software/board/hdmi-rx/hdmi-rx.service" "$stage/hdmi-rx/"
  for f in $HDMI_RX_FILES; do cp "$here/$f" "$stage/hdmi-rx/"; done
fi
for f in $SERVICES; do cp "$here/$f" "$stage/services/"; done
for f in $DROPINS; do cp "$here/${f%%:*}" "$stage/dropins/${f##*/}"; done
for f in $TARBALLS; do cp "$(abs "$f")" "$stage/tarballs/"; done
if [ $optional = 1 ]; then
  stage_boot $OPTIONAL_BOOT_FILES
  for d in $OPTIONAL_MODULES_DIRS; do cp "$(abs "$d")"/*.ko "$stage/modules/"; done
  for f in $OPTIONAL_FIRMWARE_FILES; do cp "$(abs "$f")" "$stage/firmware/"; done
  for f in $OPTIONAL_TARBALLS; do cp "$(abs "$f")" "$stage/tarballs/"; done
  for f in $OPTIONAL_OPT_FILES; do cp "$root/firmware/targets/$board/$f" "$stage/opt/"; done
  for f in $OPTIONAL_SERVICES; do cp "$root/firmware/targets/$board/$f" "$stage/services/"; done
fi
stage_extra

# the install step, run as root on the target with BOOT_DIR ROOTFS_DIR (on the board: /mnt/boot /)
dropin_dirs=$(for f in $DROPINS; do echo "${f#*:}" | sed 's|/[^/]*$||'; done | sort -u | tr '\n' ' ')
cat > "$stage/apply.sh" <<EOF
#!/bin/bash
set -euo pipefail
cd "\$(dirname "\$0")"
boot=\$1 rootfs=\$2 stage=\$PWD
release=$release
[ -f "\$boot/BOOT.bin" ] || { echo "\$boot has no BOOT.bin: not the $board boot partition" >&2; exit 1; }
[ -d "\$rootfs/etc/systemd/system" ] || { echo "\$rootfs is not a root file system" >&2; exit 1; }
# the modules go to the running kernel's directory: it must be the kernel of this build
if [ "$KERNEL_PACKAGES" != 1 ]; then
  [ -d "\$rootfs/lib/modules/\$release" ] || { echo "\$rootfs has no kernel \$release (modules must match the installed kernel)" >&2; exit 1; }
fi
for f in $BOOT_BACKUP; do
  [ -f "\$boot/\$f" ] && [ ! -f "\$boot/\$f.bak-hdmi" ] && cp -p "\$boot/\$f" "\$boot/\$f.bak-hdmi"
  true
done
install -m 0644 boot/* "\$boot/"
if [ "$KERNEL_PACKAGES" = 1 ]; then
  if [ "\$rootfs" = / ]; then
    dpkg -i ./linux-image-*.deb ./linux-headers-*.deb
  else
    dpkg-deb -x ./linux-image-*.deb "\$rootfs"
    dpkg-deb -x ./linux-headers-*.deb "\$rootfs"
    depmod -b "\$rootfs" "\$release"
  fi
fi
if ls modules/*.ko >/dev/null 2>&1; then
  mkdir -p "\$rootfs/lib/modules/\$release/extra"
  install -m 0644 modules/*.ko "\$rootfs/lib/modules/\$release/extra/"
  depmod -b "\$rootfs" "\$release"
fi
if ls firmware/* >/dev/null 2>&1; then mkdir -p "\$rootfs/lib/firmware"; install -m 0644 firmware/* "\$rootfs/lib/firmware/"; fi
for t in tarballs/*.tar.gz; do [ -f "\$t" ] && tar -xzf "\$t" -C "\$rootfs"; done
mkdir -p "\$rootfs/etc/systemd/system/multi-user.target.wants" $(for d in $dropin_dirs; do printf '"$rootfs/etc/systemd/system/%s" ' "$d"; done)
if [ -n "$OPT_DIR" ]; then mkdir -p "\$rootfs$OPT_DIR"; for f in opt/*; do [ -f "\$f" ] && install -m 0755 "\$f" "\$rootfs$OPT_DIR/"; done; fi
if ls hdmi-rx/* >/dev/null 2>&1; then
  mkdir -p "\$rootfs/opt/hdmi-rx"
  install -m 0755 hdmi-rx/hdmi_rx_setup.sh "\$rootfs/opt/hdmi-rx/"
  for f in hdmi-rx/*; do case \$f in */hdmi_rx_setup.sh|*/hdmi-rx.service) ;; *) install -m 0644 "\$f" "\$rootfs/opt/hdmi-rx/" ;; esac; done
  install -m 0644 hdmi-rx/hdmi-rx.service "\$rootfs/etc/systemd/system/"
  ln -sf /etc/systemd/system/hdmi-rx.service "\$rootfs/etc/systemd/system/multi-user.target.wants/hdmi-rx.service"
fi
for s in services/*.service; do
  [ -f "\$s" ] || continue
  install -m 0644 "\$s" "\$rootfs/etc/systemd/system/"
  ln -sf "/etc/systemd/system/\$(basename "\$s")" "\$rootfs/etc/systemd/system/multi-user.target.wants/\$(basename "\$s")"
done
$(for f in $DROPINS; do printf 'install -m 0644 "dropins/%s" "$rootfs/etc/systemd/system/%s"\n' "${f##*/}" "${f#*:}"; done)
$APPLY_EXTRA
sync
echo "installed: \$boot/{$(ls "$stage/boot" | tr '\n' ',' | sed 's/,$//')}, kernel \$release$([ "$KERNEL_PACKAGES" = 1 ] && echo " (packages)"),"
echo "  $(ls "$stage/modules" 2>/dev/null | wc -l) modules in /lib/modules/\$release/extra, ${OPT_DIR:-no test directory}$([ -n "$HDMI_RX_FILES" ] && echo ", /opt/hdmi-rx + hdmi-rx.service")$([ -n "$SERVICES" ] && echo ", $SERVICES")"
echo "$MENU_NOTE"
$([ $optional = 1 ] && printf 'echo "%s"' "$OPTIONAL_NOTE")
EOF
chmod +x "$stage/apply.sh"

if [ "$2" = --ssh ]; then
  host=$3
  dir=$(ssh "$host" mktemp -d)
  scp -q -r "$stage"/. "$host:$dir/"
  ssh "$host" "mountpoint -q /mnt/boot || sudo mount /mnt/boot; sudo $dir/apply.sh /mnt/boot /; rm -rf $dir"
else
  [ -d "$2" ] && [ -d "$3" ] || { echo "BOOT_DIR/ROOTFS_DIR are not directories" >&2; exit 1; }
  "$stage/apply.sh" "$(cd "$2" && pwd)" "$(cd "$3" && pwd)"
fi
