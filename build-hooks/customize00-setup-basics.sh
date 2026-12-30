#!/bin/bash
#
# Install base packages and perform basic configuration:
#
#  * set hostname and update /etc/hosts
#  * setup security updates and update system
#  * configute default network interface
#
source "$(dirname $(realpath ${BASH_SOURCE[0]}))/../functions.sh"
config "$(dirname $0)/../config.sh" || error "Cannot read config.sh: $1"
config "$(dirname $0)/../config-local.sh"
ensure_ROOT $1

#
# Config variables
#
: ${CONFIG_DEBIAN_ARCH:=amd64}
: ${CONFIG_DEBIAN_RELEASE:=trixie}
: ${CONFIG_HOSTNAME:="${CONFIG_DEBIAN_RELEASE}-${CONFIG_DEBIAN_ARCH}"}
: ${CONFIG_DEFAULT_NET_IFACE:=}
: ${CONFIG_TIMEZONE:=$(cat /etc/timezone)}
: ${CONFIG_JOURNALD_SystemMaxUse=128M}
: ${CONFIG_JOURNALD_SystemKeepFree=128M}

#
#
# Install package signing keys for Debian ports
#
# for key_id in B523E5F3FC4E5F2C 8D69674688B6CB36; do
#     sudo mkdir -p "$ROOT/root/.gnupg"
#     sudo gpg --no-default-keyring --primary-keyring "$ROOT/root/.gnupg/pubring.kbx" \
#              --keyserver keyserver.ubuntu.com --recv-key $key_id
#     sudo gpg --no-default-keyring --primary-keyring "$ROOT/root/.gnupg/pubring.kbx" \
#              --export $key_id | sudo tee -a "$ROOT/etc/apt/trusted.gpg.d/debian-$key_id.gpg"
# done

#
# Install base packages
#
chroot "${ROOT}" /usr/bin/apt-get --allow-unauthenticated update
chroot "${ROOT}" /usr/bin/apt-get --allow-unauthenticated -y install \
    adduser base-files base-passwd bash bsdutils \
    coreutils dash netbase \
    debianutils diffutils dpkg e2fsprogs findutils gpgv grep gzip \
    hostname init-system-helpers libbz2-1.0 libc-bin libc6 libgcc1 \
    libgmp10 liblz4-1 liblzma5 libstdc++6 login mawk \
    mount passwd perl-base sed tar \
    tzdata util-linux zlib1g nano wget busybox net-tools \
    iproute2 iputils-ping ca-certificates less \
    apt-utils openssh-client \
    sudo bash-completion tmux adduser acl ethtool \
    procps udev locales zip unzip \
    lsb-release dbus man \
    qemu-guest-agent \
    polkitd kmod
    # libgnutls30 \

# polkitd kmod is requred for systemd


#
# Install systemd
#

# When installing systemd, we have to umount /proc in
# chroot. This is because setting ACLs on guestmount-mounted
# filesystem does not work - despite using acl,user_xattr ext4
# options. Umounting /proc causes postinst script to skip
# ACL setting.
#
# See https://salsa.debian.org/systemd-team/systemd/-/blob/debian/master/debian/systemd.postinst#L46-L53
#
# Sigh!
if findmnt "${ROOT}"; then
    sleep 1
    chroot "${ROOT}" umount /proc
    chroot "${ROOT}" /usr/bin/apt-get --allow-unauthenticated -y install \
        systemd systemd-sysv libnss-resolve systemd-resolved
    chroot "${ROOT}" mount -t proc proc /proc
else
    chroot "${ROOT}" /usr/bin/apt-get --allow-unauthenticated -y install \
        systemd systemd-sysv libnss-resolve systemd-resolved
fi
chroot "${ROOT}" dpkg --configure -a

#
# Configure systemd-resolved.
#
sudo mkdir "$ROOT/etc/systemd/resolved.conf.d"
echo "
[Resolve]
# Quad9:      9.9.9.9 2620:fe::fe
# Cloudflare: 1.1.1.1 1.0.0.1 2606:4700:4700::1111 2606:4700:4700::1001
# Google:     8.8.8.8 8.8.4.4 2001:4860:4860::8888 2001:4860:4860::8844
FallbackDNS=9.9.9.9 2620:fe::fe 1.1.1.1 2606:4700:4700::1111
" | sudo tee "$ROOT/etc/systemd/resolved.conf.d/fallback.conf"
# Make /etc/resolv.conf a link to systemd-resolved managed file. On newer Debian versions
# (newer than Bullseye) this is done automagically as part of package installation.
# On older systems, it has (?) to be done manually. Hence the check.
if test ! -L "$ROOT/etc/resolv.conf"; then
    (cd "$ROOT/etc" && sudo rm -f resolv.conf && sudo ln -s ../run/systemd/resolve/resolv.conf)
fi
# Now, we have to mount real resolv.conf over (symlinked, systemd-resolved-managed resolv.conf)
# in currently being built chROOT to make sure name resolution is still working (since symlinked
# file does not exist yet or does not contain sensible information).
sudo mount -o bind "/etc/resolv.conf" "$ROOT/etc/resolv.conf"

#
# Install systemd-timesyncd
#
chroot "${ROOT}" /usr/bin/apt-get --allow-unauthenticated -y install \
    systemd-timesyncd || true

#
# Configure machine ID. Note, that for some reason, contents of this
# file does not survive mmdebstrap, so if CONFIG_MACHINE_ID set, we
# initialize $ROOT/etc/machine-id in `build.sh` again.
#
# See https://wiki.debian.org/MachineId
#
echo "$CONFIG_MACHINE_ID" | sudo tee "$ROOT/etc/machine-id"

#
# Configure hostname and /etc/hosts
#
echo "$CONFIG_HOSTNAME" > "$ROOT/etc/hostname"
hostname_only=${CONFIG_HOSTNAME%%.*}
hostname_fqdn=${CONFIG_HOSTNAME}
if [ "x$hostname_only" == "x$hostname_fqdn" ]; then
    sudo sed -i -e "s/localhost/localhost $hostname_only/g" "$ROOT/etc/hosts"
else
    sudo sed -i -e "s/localhost/localhost $hostname_only $hostname_fqdn/g" "$ROOT/etc/hosts"
fi

#
# Configure timezone
#
echo "$CONFIG_TIMEZONE" | sudo tee "$ROOT/etc/timezone"
rm -f "${ROOT}/etc/localtime"
chroot "${ROOT}" ln -s "/usr/share/zoneinfo/$CONFIG_TIMEZONE" "/etc/localtime"

#
# Setup Debian security repo and update
#
if grep debian "$ROOT/etc/apt/sources.list" > /dev/null; then
    if [ "$CONFIG_DEBIAN_RELEASE" == "buster" ]; then
        suites=$(grep '^deb' "$ROOT/etc/apt/sources.list" | tail -n 1 | cut -d ' ' -f 4,5,6,7,8)
        echo "deb http://security.debian.org/debian-security buster/updates $suites" | sudo tee -a "$ROOT/etc/apt/sources.list"
    elif [ "$CONFIG_DEBIAN_RELEASE" != "sid" ]; then
        suites=$(grep '^deb' "$ROOT/etc/apt/sources.list" | tail -n 1 | cut -d ' ' -f 4,5,6,7,8)
        codename=$(grep '^deb' "$ROOT/etc/apt/sources.list" | tail -n 1 | cut -d ' ' -f 3)
        echo "deb http://security.debian.org/debian-security $codename-security $suites" | sudo tee -a "$ROOT/etc/apt/sources.list"
    fi
elif grep ubuntu "$ROOT/etc/apt/sources.list" > /dev/null; then
    suites=$(grep '^deb' "$ROOT/etc/apt/sources.list" | tail -n 1 | cut -d ' ' -f 4,5,6,7,8)
    codename=$(grep '^deb' "$ROOT/etc/apt/sources.list" | tail -n 1 | cut -d ' ' -f 3)
    echo "deb http://security.ubuntu.com/ubuntu $codename-security $suites" | sudo tee -a "$ROOT/etc/apt/sources.list"
fi
chroot "$ROOT" apt update
chroot "$ROOT" apt upgrade --allow-unauthenticated -y

#
# Configure network
#
if [ -d "$ROOT/etc/network/interfaces.d" ]; then
    # Use "old" Debian-style config
    if [ ! -z "$CONFIG_DEFAULT_NET_IFACE" ]; then
        echo "
# auto $CONFIG_DEFAULT_NET_IFACE
allow-hotplug $CONFIG_DEFAULT_NET_IFACE
iface $CONFIG_DEFAULT_NET_IFACE inet dhcp
"       | sudo tee "$ROOT/etc/network/interfaces.d/$CONFIG_DEFAULT_NET_IFACE"
    else
        warn "CONFIG_DEFAULT_NET_IFACE not defined, network NOT CONFIGURED!"
    fi
elif [ -d "$ROOT/etc/systemd/network" ]; then
    # Use "modern" systemd-networkd config
    #
    # First, configure "default" network that should work in most cases
    #
    echo "[Match]
# Ethernet network interface names are assigned as follows:
#
#  * eno: Names containing the index numbers (PCI on-board index) provided by firmware/BIOS for on-board devices, example: eno1 (eno = Onboard).
#  * end: Names containing the index numbers (DeviceTree alias index) provided by firmware/BIOS for on-board devices, example: end0 (end = DeviceTree), e.g. for embedded systems.
#  * ens: Names containing the PCI Express hotplug slot numbers provided by the firmware/BIOS, example: ens1 (ens = Slot).
#  * enp: Names containing the physical/geographical location of the hardware's port, example: enp2s0 (enp = Position).
#  * enx: Names containing the MAC address of the interface (example: enx78e7d1ea46da).
#  * eth: Classic unpredictable kernel-native ethX naming (example: eth0).
#
# Network interface name host0 is used by systemd-nspawn when using
# --network-veth.

Name=eth0 eno0 end0 ens0 host0

[Network]
DHCP=yes

[DHCPv4]
#
# Use MAC address to construct DHCP client ID (rather than IAID+DUID used
# by systemd-networkd by default).
#
# This makes the DHCP server configuration for static leases much simpler,
# since:
#
#   i) it's easier to configure (in Mikrotik at least) since client ID does
#      not change whenever you re-image the VM
#  iI) and compatible with what kernel IP DHCP autoconfiguration uses (such as
#      when mounting root over NFS)
#
ClientIdentifier=mac
"   | sudo tee "$ROOT/etc/systemd/network/99-default.network"

    #
    # Then, if CONFIG_DEFAULT_NET_IFACE is specified, configure that one
    # explicitly.
    #
    if [ ! -z "$CONFIG_DEFAULT_NET_IFACE" ]; then
        echo "
[Match]
Name=$CONFIG_DEFAULT_NET_IFACE

[Network]
DHCP=yes

[DHCPv4]
#
# Use MAC address to construct DHCP client ID (rather than IAID+DUID used
# by systemd-networkd by default).
#
# This makes the DHCP server configuration for static leases much simpler,
# since:
#
#   i) it's easier to configure (in Mikrotik at least) since client ID does
#      not change whenever you re-image the VM
#  iI) and compatible with what kernel IP DHCP autoconfiguration uses (such as
#      when mounting root over NFS)
#
ClientIdentifier=mac
"       | sudo tee "$ROOT/etc/systemd/network/98-$CONFIG_DEFAULT_NET_IFACE.network"
    fi

    #
    # Finally, enable networkd
    #
    chroot "$ROOT" systemctl enable systemd-networkd.service
fi


# Configure journald
sudo mkdir -p "$ROOT/etc/systemd/journald.conf.d"
echo "
[Journal]
SystemMaxUse=${CONFIG_JOURNALD_SystemMaxUse}
SystemKeepFree=${CONFIG_JOURNALD_SystemKeepFree}
" | sudo tee "$ROOT/etc/systemd/journald.conf.d/limits.conf"