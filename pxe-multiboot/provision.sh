#!/bin/bash
# Provision a PXE server (dnsmasq TFTP + proxyDHCP, nginx) that installs a
# headless Debian 13 (trixie) on UEFI clients, unattended.
set -euo pipefail

# PXE_FLEET=1: render a static boot set for a CI fleet instead (nothing is
# installed or served here).
if [ "${PXE_FLEET:-0}" = 1 ]; then exec bash "$(dirname "${BASH_SOURCE[0]}")/fleet-render.sh"; fi
: "${PXE_SSH_KEY:?}" "${PXE_ADMIN_USER:=admin}" "${PXE_DISK:=/dev/nvme0n1}"
: "${PXE_HOSTNAME_PREFIX:=ci-runner}" "${PXE_DHCP_MODE:=proxy}" "${PXE_LOADER:=grub}"
: "${PXE_WIFI_SSID:=}" "${PXE_WIFI_PSK:=}" "${PXE_HOSTS:=}"
# Only a public key goes on the hosts; a private key here is a mistake.
case "$PXE_SSH_KEY" in ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-*|sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-*) ;;
  *) echo "PXE_SSH_KEY must be one OpenSSH public key line" >&2; exit 1;; esac
case "$PXE_SSH_KEY" in *PRIVATE*|*$'\n'*|*\'*) echo "PXE_SSH_KEY must be one OpenSSH public key line" >&2; exit 1;; esac
# PXE_HOSTS="<mac>=<name> ...": DHCP host names for full/isolated mode (proxy mode: set them on the router).
for h in $PXE_HOSTS; do
  [[ $h =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}=[a-z][a-z0-9-]{0,40}$ ]] || { echo "PXE_HOSTS entry '$h' is not <lowercase mac>=<name>" >&2; exit 1; }
  case " ${seen:-} " in *" ${h%%=*} "*) echo "PXE_HOSTS lists ${h%%=*} twice" >&2; exit 1;; esac
  seen="${seen:-} ${h%%=*}"
done
if [ -n "$PXE_HOSTS" ] && [ "$PXE_DHCP_MODE" = proxy ]; then
  echo "warning: PXE_HOSTS is ignored in proxy mode; set the reservations on the router" >&2
fi
SUITE=trixie
MIRROR=https://deb.debian.org/debian
TFTP=/srv/tftp
WWW=/var/www/pxe
PRESEED_TPL=${PRESEED_TPL:-/tmp/preseed.cfg.tpl}
NETBOOT_URL=$MIRROR/dists/$SUITE/main/installer-amd64/current/images/netboot/netboot.tar.gz
FIRMWARE_URL=https://cdimage.debian.org/cdimage/firmware/$SUITE/current/firmware.cpio.gz
SKIP_NETWORK_SERVICES=${SKIP_NETWORK_SERVICES:-0}   # 1 = render configs only (tests)

log() { echo "==> $*"; }

# The bridged NIC is the last non-loopback, non-NAT interface; allow override.
if [ -z "${PXE_NIC:-}" ]; then
  PXE_NIC=$(ip -o -4 addr show scope global | awk '$4 !~ /^10\.0\.2\./ {print $2}' | tail -n1)
fi
[ -n "$PXE_NIC" ] || { echo "no bridged NIC found; set PXE_NIC" >&2; exit 1; }
if [ "$PXE_DHCP_MODE" = isolated ]; then
  # Cable runs straight to the target (no router): this VM is the LAN's
  # gateway, DHCP server and NAT to the internet (via the VM's NAT NIC).
  PXE_IP=192.168.77.1
  UPLINK=$(ip -o -4 route show default | awk '{print $5}' | head -n1)
  cat > /etc/systemd/system/pxe-lan.service <<EOF
[Unit]
Description=Static address and NAT for the PXE LAN
After=network-online.target
Before=dnsmasq.service nginx.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'ip addr flush dev $PXE_NIC; ip addr add $PXE_IP/24 dev $PXE_NIC; ip link set $PXE_NIC up; sysctl -qw net.ipv4.ip_forward=1; nft delete table ip pxe_nat 2>/dev/null; nft add table ip pxe_nat; nft "add chain ip pxe_nat post { type nat hook postrouting priority 100; }"; nft add rule ip pxe_nat post oifname "$UPLINK" masquerade'
[Install]
WantedBy=multi-user.target
EOF
  # Drop Vagrant's DHCP stanza for the bridged NIC so it can't overwrite the static address
  sed -i '/^#VAGRANT-BEGIN/,/^#VAGRANT-END/d' /etc/network/interfaces
  apt-get install -qy nftables >/dev/null
  systemctl daemon-reload
  [ "$SKIP_NETWORK_SERVICES" = 1 ] || systemctl enable --now pxe-lan.service
fi
PXE_IP=${PXE_IP:-$(ip -4 -o addr show "$PXE_NIC" | awk '{print $4}' | cut -d/ -f1 | head -n1)}
[ -n "$PXE_IP" ] || { echo "no IPv4 on $PXE_NIC (bridge to a wired NIC with DHCP)" >&2; exit 1; }
log "serving from $PXE_NIC / $PXE_IP (mode: $PXE_DHCP_MODE)"

log "installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -qy dnsmasq nginx-light curl ca-certificates ipxe

log "fetching Debian $SUITE netboot + firmware bundle"
mkdir -p "$TFTP" "$WWW"
cache=/var/cache/pxe; mkdir -p $cache
curl -fsSL -o $cache/netboot.SHA256SUMS  "${NETBOOT_URL%/netboot/netboot.tar.gz}/SHA256SUMS"
curl -fsSL -o $cache/firmware.SHA256SUMS "${FIRMWARE_URL%/firmware.cpio.gz}/SHA256SUMS"
[ -s $cache/netboot.tar.gz ]  || curl -fsSL -o $cache/netboot.tar.gz  "$NETBOOT_URL"
[ -s $cache/firmware.cpio.gz ] || curl -fsSL -o $cache/firmware.cpio.gz "$FIRMWARE_URL"
# Verify (cached files too) against the checksums published on the Debian mirrors
want=$(grep -E ' \./netboot/netboot\.tar\.gz$' $cache/netboot.SHA256SUMS | awk '{print $1}')
[ -n "$want" ] && echo "$want  $cache/netboot.tar.gz" | sha256sum -c - || { rm -f $cache/netboot.tar.gz; echo "netboot.tar.gz checksum failed" >&2; exit 1; }
want=$(grep -E ' firmware\.cpio\.gz$' $cache/firmware.SHA256SUMS | awk '{print $1}')
[ -n "$want" ] && echo "$want  $cache/firmware.cpio.gz" | sha256sum -c - || { rm -f $cache/firmware.cpio.gz; echo "firmware.cpio.gz checksum failed" >&2; exit 1; }
tar -xzf $cache/netboot.tar.gz -C "$TFTP"
install -m 644 $cache/firmware.cpio.gz "$TFTP/debian-installer/amd64/firmware.cpio.gz"
# shim fetches grubx64.efi (and grub fetches its config) relative to the TFTP root
ln -sfn debian-installer/amd64/grubx64.efi "$TFTP/grubx64.efi"
ln -sfn debian-installer/amd64/grub "$TFTP/grub"
ln -sfn debian-installer/amd64/grub/grub.cfg "$TFTP/grub.cfg"

# iPXE path (PXE_LOADER=ipxe; needs Secure Boot off): its own NIC drivers, no GRUB.
mkdir -p "$WWW/d-i"
ln -sfn "$TFTP/debian-installer/amd64/linux" "$WWW/d-i/linux"
ln -sfn "$TFTP/debian-installer/amd64/initrd.gz" "$WWW/d-i/initrd.gz"
ln -sfn "$TFTP/debian-installer/amd64/firmware.cpio.gz" "$WWW/d-i/firmware.cpio.gz"
cp /usr/lib/ipxe/ipxe.efi "$TFTP/ipxe.efi"
cat > "$WWW/boot.ipxe" <<EOF
#!ipxe
kernel http://$PXE_IP/d-i/linux auto=true priority=critical netcfg/choose_interface=\${netX/mac} netcfg/get_hostname=$PXE_HOSTNAME_PREFIX netcfg/get_domain=local passwd/username=$PXE_ADMIN_USER url=http://$PXE_IP/preseed.cfg initrd=initrd.gz initrd=firmware.cpio.gz --- quiet
initrd --name initrd.gz http://$PXE_IP/d-i/initrd.gz
initrd --name firmware.cpio.gz http://$PXE_IP/d-i/firmware.cpio.gz
boot
EOF
# USB stick fallback (when the firmware's own PXE fails): ipxe.efi as the stick's
# EFI/BOOT/BOOTX64.EFI runs autoexec.ipxe from the stick, which chains to boot.ipxe
# here. usb-stick.sh writes both onto a mounted FAT32 stick.
ln -sfn "$TFTP/ipxe.efi" "$WWW/ipxe.efi"
printf '#!ipxe\ndhcp\nchain http://%s/boot.ipxe\n' "$PXE_IP" > "$WWW/autoexec.ipxe"

# UEFI menu. $net_default_server is the TFTP server the client booted from,
# so the server's IP never needs to be baked in.
cat > "$TFTP/debian-installer/amd64/grub/grub.cfg" <<'EOF'
set default=0
set timeout=5
menuentry 'Automated headless Debian 13 install (WIPES the target disk)' {
    linux  /debian-installer/amd64/linux auto=true priority=critical netcfg/choose_interface=auto BOOTIF=01-${net_default_mac} netcfg/get_hostname=@@HOSTNAME_PREFIX@@ netcfg/get_domain=local passwd/username=@@ADMIN_USER@@ url=http://${net_default_server}/preseed.cfg vga=788 --- quiet
    initrd /debian-installer/amd64/initrd.gz /debian-installer/amd64/firmware.cpio.gz
}
menuentry 'Manual Debian 13 install' {
    linux  /debian-installer/amd64/linux vga=788 --- quiet
    initrd /debian-installer/amd64/initrd.gz /debian-installer/amd64/firmware.cpio.gz
}
EOF

sed -i -e "s|@@ADMIN_USER@@|$PXE_ADMIN_USER|g" -e "s|@@HOSTNAME_PREFIX@@|$PXE_HOSTNAME_PREFIX|g" "$TFTP/debian-installer/amd64/grub/grub.cfg"

log "rendering preseed"
esc() { printf '%s' "$1" | sed -e 's/[\/&|]/\\&/g'; }
sed -e "s|@@ADMIN_USER@@|$(esc "$PXE_ADMIN_USER")|g" \
    -e "s|@@DISK@@|$(esc "$PXE_DISK")|g" \
    -e "s|@@HOSTNAME_PREFIX@@|$(esc "$PXE_HOSTNAME_PREFIX")|g" \
    -e "s|@@SSH_KEY@@|$(esc "$PXE_SSH_KEY")|g" \
    -e "s|@@PXE_IP@@|$PXE_IP|g" \
    "$PRESEED_TPL" > "$WWW/preseed.cfg"
chmod 644 "$WWW/preseed.cfg"
# The preseed must hold no password, hash, Wi-Fi key or private key. (The optional
# wifi.sh below does carry the Wi-Fi key, over plain HTTP; CI hosts don't use it.)
bash "$(dirname "$PRESEED_TPL")/validate.sh" "$WWW/preseed.cfg"

# Optional Wi-Fi profile for the installed host (NetworkManager, any wlan).
rm -f "$WWW/wifi.sh"
if [ -n "$PXE_WIFI_SSID" ]; then
  [ ${#PXE_WIFI_PSK} -ge 8 ] || { echo "PXE_WIFI_PSK must be 8+ chars" >&2; exit 1; }
  case "$PXE_WIFI_SSID$PXE_WIFI_PSK" in *\'*|*\"*|*\\*|*$'\n'*) echo "quotes, backslashes and newlines are not supported in the Wi-Fi SSID/PSK" >&2; exit 1;; esac
  cat > "$WWW/wifi.sh" <<EOF
#!/bin/sh
# usage: wifi.sh /target
d="\$1/etc/NetworkManager/system-connections"
mkdir -p "\$d"
cat > "\$d/wifi.nmconnection" <<'NM'
[connection]
id=wifi
type=wifi
autoconnect=true

[wifi]
mode=infrastructure
ssid=$PXE_WIFI_SSID

[wifi-security]
key-mgmt=wpa-psk
psk=$PXE_WIFI_PSK

[ipv4]
method=auto

[ipv6]
method=auto
NM
chmod 600 "\$d/wifi.nmconnection"
EOF
  log "Wi-Fi profile for '$PXE_WIFI_SSID' will be served at http://$PXE_IP/wifi.sh (LAN-visible, see README)"
fi

cat > /etc/nginx/sites-available/pxe <<EOF
server { listen $PXE_IP:80 default_server; root $WWW; autoindex off; }
EOF
ln -sf /etc/nginx/sites-available/pxe /etc/nginx/sites-enabled/pxe
rm -f /etc/nginx/sites-enabled/default

log "configuring dnsmasq"
{
  echo "port=0"
  echo "interface=$PXE_NIC"
  echo "bind-interfaces"
  echo "enable-tftp"
  echo "tftp-root=$TFTP"
  echo "log-dhcp"
  if [ "$PXE_DHCP_MODE" = full ] || [ "$PXE_DHCP_MODE" = isolated ]; then
    net=$(echo "$PXE_IP" | cut -d. -f1-3)
    echo "dhcp-range=$net.100,$net.200,12h"
    echo "dhcp-option=option:router,$PXE_IP"
    echo "dhcp-option=option:dns-server,1.1.1.1,9.9.9.9"
    for h in $PXE_HOSTS; do echo "dhcp-host=${h%%=*},${h#*=}"; done
    echo "dhcp-match=set:efi64,option:client-arch,7"
    echo "dhcp-match=set:efi64,option:client-arch,9"
    if [ "$PXE_LOADER" = ipxe ]; then
      echo "dhcp-match=set:ipxe,175"
      echo "dhcp-boot=tag:ipxe,http://$PXE_IP/boot.ipxe"
      echo "dhcp-boot=tag:efi64,tag:!ipxe,ipxe.efi"
    else
      echo "dhcp-boot=tag:efi64,debian-installer/amd64/bootnetx64.efi"
    fi
  else
    # proxyDHCP: the existing router keeps handing out addresses
    echo "dhcp-range=$PXE_IP,proxy"
    echo 'pxe-prompt="PXE: Debian 13",3'
    echo 'pxe-service=x86-64_EFI,"Debian 13 headless (UEFI)",debian-installer/amd64/bootnetx64.efi'
    echo 'pxe-service=BC_EFI,"Debian 13 headless (UEFI)",debian-installer/amd64/bootnetx64.efi'
  fi
} > /etc/dnsmasq.d/pxe.conf

dnsmasq --test

if [ "$SKIP_NETWORK_SERVICES" != 1 ]; then
  systemctl enable --now dnsmasq nginx
  systemctl restart dnsmasq nginx
  curl -fsS -o /dev/null "http://$PXE_IP/preseed.cfg"
fi
log "ready: PXE boot a UEFI machine on this LAN. Preseed: http://$PXE_IP/preseed.cfg"
