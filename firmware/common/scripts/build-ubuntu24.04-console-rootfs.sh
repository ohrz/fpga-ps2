#!/bin/bash
### Build Ubuntu 24.04 (console) RootFS
#
# Runs inside the chroot, started by create-ubuntu-rootfs.sh (FLOW=rootfs make build).
# Expects in /: platform.sh (PLATFORM, ROOTFS_LOCALE, ROOTFS_TIMEZONE, ROOTFS_FALLBACK_DNS), hostname,
# debian/<version>/Kernel/*.deb, software/, pl/, optional hdmi-rx/.  No questions: locale and time zone
# come from platform.sh, the passwords of root and fpga are set afterwards by
# create-ubuntu-rootfs.sh (chpasswd).

set -euo pipefail

source /platform.sh
echo "Build Ubuntu 24.04 console rootfs for $PLATFORM ($ROOTFS_LOCALE, $ROOTFS_TIMEZONE)"

export LANG=C
export DEBIAN_FRONTEND=noninteractive

#### Setup APT

/debootstrap/debootstrap --second-stage

cat <<EOT > /etc/apt/sources.list
deb http://ports.ubuntu.com/ubuntu-ports noble main restricted universe multiverse
deb-src http://ports.ubuntu.com/ubuntu-ports noble main restricted universe multiverse
deb http://ports.ubuntu.com/ubuntu-ports noble-updates main restricted universe multiverse
deb-src http://ports.ubuntu.com/ubuntu-ports noble-updates main restricted universe multiverse
deb http://ports.ubuntu.com/ubuntu-ports noble-security main restricted universe multiverse
deb-src http://ports.ubuntu.com/ubuntu-ports noble-security main restricted universe multiverse
EOT

cat <<EOT > /etc/apt/apt.conf.d/71-no-recommends
APT::Install-Recommends "0";
APT::Install-Suggests   "0";
EOT

apt-get update  -y
apt-get upgrade -y

#### Install Core applications

apt-get install -y locales dialog tzdata
apt-get install -y net-tools openssh-server ntpdate resolvconf sudo less hwinfo ntp tcsh zsh file htop git ca-certificates
# Boards without a battery-backed RTC (zybo-z7-20) boot with a clock in the past; until ntpsec
# steps, apt rejects the release files ("not valid yet"). fake-hwclock restores the last saved time at boot (saved
# hourly and at shutdown, first at install, i.e. the build time of the rootfs).
apt-get install -y fake-hwclock

#### Locale and time zone

sed -i "s/^# *\(${ROOTFS_LOCALE} \)/\1/" /etc/locale.gen
locale-gen
update-locale LANG="$ROOTFS_LOCALE"

ln -sf "/usr/share/zoneinfo/$ROOTFS_TIMEZONE" /etc/localtime
echo "$ROOTFS_TIMEZONE" > /etc/timezone
dpkg-reconfigure -f noninteractive tzdata

#### Setup hostname

cp /hostname /etc/hostname

#### root (password: create-ubuntu-rootfs.sh)

cat <<EOT >> /etc/securetty
# Seral Port for Xilinx Zynq
ttyPS0
ttyPS1
EOT

#### Add fpga user (password: create-ubuntu-rootfs.sh)

adduser --disabled-password --gecos "" fpga
echo "fpga ALL=(ALL:ALL) ALL" > /etc/sudoers.d/fpga
# /dev/video*, /dev/media*, /dev/v4l-subdev*, /dev/dri/* without sudo (HDMI capture and output)
adduser fpga video

#### Setup sshd config

sed -i -e 's/#PasswordAuthentication/PasswordAuthentication/g' /etc/ssh/sshd_config

#### Setup fstab

cat <<EOT > /etc/fstab
none            /config         configfs        defaults        0       0
EOT

#### Setup /lib/firmware

mkdir -p /lib/firmware/ti-connectivity /lib/firmware/mchp

#### Install Development applications
apt-get install -y build-essential
apt-get install -y pkg-config
apt-get install -y curl
apt-get install -y git git-lfs
apt-get install -y kmod
apt-get install -y flex bison
apt-get install -y u-boot-tools device-tree-compiler
apt-get install -y libssl-dev
#apt-get install -y socat
#apt-get install -y ruby rake ruby-msgpack ruby-serialport
#apt-get install -y python3 python3-dev python3-setuptools python3-wheel python3-pip python3-numpy
apt-get install -y wget

#pip3 install msgpack-rpc-python

# Need this for FPGA development
apt-get install -y fpga-manager-xlnx fpgatools devmem2
apt-get install -y nano

# partition and check SD cards from the board (fdisk/sfdisk, mkfs.vfat/fsck.vfat of the boot partition)
apt-get install -y fdisk dosfstools

# network tests (PL Ethernet), i2c-tools for the ZCU106 loader (Si5328)
apt-get install -y ethtool iperf3 sysstat i2c-tools

# video (HDMI in/out of the PL designs): v4l2-ctl/media-ctl, modetest, fbset, gpioset, GStreamer (list of
# targets/*/sw/hdmi/README.md)
apt-get install -y v4l-utils libdrm-tests fbset gpiod gstreamer1.0-tools gstreamer1.0-plugins-base \
    gstreamer1.0-plugins-good gstreamer1.0-plugins-bad

# for TCF-Agent
apt-get install -y uuid-dev

# for Linux kernel build
apt-get install -y bc debhelper rsync cpio
apt-get install -y pkg-config libncurses-dev

apt-get install -y network-manager

#### Make eth0 managed by network-manager
cat <<EOT >/etc/NetworkManager/conf.d/10-globally-managed-devices.conf
[keyfile]
unmanaged-devices=none
EOT

#### NFS root (network boot): NetworkManager keeps its hands off the interfaces, the kernel
#### configured the boot interface (ip=...) and a DHCP lease with another address would cut the root
cat <<'EOT' >/etc/udev/rules.d/75-nfsroot-nm-unmanaged.rules
ACTION=="add", SUBSYSTEM=="net", IMPORT{cmdline}="root"
ACTION=="add", SUBSYSTEM=="net", ENV{root}=="/dev/nfs", ENV{NM_UNMANAGED}="1"
EOT
# and then gets no DNS server from NetworkManager: systemd-resolved falls back to this one
mkdir -p /etc/systemd/resolved.conf.d
printf '[Resolve]\nFallbackDNS=%s\n' "$ROOTFS_FALLBACK_DNS" > /etc/systemd/resolved.conf.d/10-fallback-dns.conf

# gcc: build-essential of noble is gcc 13 (the ubuntu-toolchain-r PPA was a 22.04 leftover)
gcc --version | head -1

#### Move Debian Package to /home/fpga/debian, install the kernel (same build as boot/Image)
mv /debian		/home/fpga/
chown fpga:fpga -R	/home/fpga/debian
dpkg -i /home/fpga/debian/*/Kernel/*.deb

mv /software	/home/fpga/
chown fpga:fpga -R	/home/fpga/software

mv /pl			/home/fpga/
chown fpga:fpga -R	/home/fpga/pl

# HDMI input setup (staged by FLOW=rootfs only for boards with sw/hdmi/hdmi-rx.conf)
if [ -d /hdmi-rx ]; then
    install -d /opt/hdmi-rx
    install -m 0755 /hdmi-rx/hdmi_rx_setup.sh /opt/hdmi-rx/
    find /hdmi-rx -maxdepth 1 -type f ! -name hdmi_rx_setup.sh ! -name hdmi-rx.service -exec install -m 0644 {} /opt/hdmi-rx/ \;
    install -m 0644 /hdmi-rx/hdmi-rx.service /etc/systemd/system/
    systemctl enable hdmi-rx.service
    rm -rf /hdmi-rx
fi

mkdir /home/fpga/git
cd  /home/fpga/git
# udmabuf, tcf agent (a failed clone does not stop the build)
git clone https://github.com/ikwzm/udmabuf.git || echo "WARNING: clone of udmabuf failed"
git clone https://gitlab.eclipse.org/eclipse/tcf/tcf.agent.git || echo "WARNING: clone of tcf.agent failed"
cd /

chown fpga:fpga -R /home/fpga/git

#### Clean up
rm -f /hostname /platform.sh
apt-get clean

##### Create Debian Package List
dpkg -l > /dpkg-console-list.txt
