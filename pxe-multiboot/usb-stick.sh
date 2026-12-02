#!/bin/bash
# Make a USB boot stick for a machine whose firmware PXE does not work.
#   usb-stick.sh <mounted FAT32 stick> <PXE server IP[:port]>
# Copies the running PXE server's ipxe.efi to EFI/BOOT/BOOTX64.EFI and its
# autoexec.ipxe to the stick's root. Booting the stick (Secure Boot off) runs
# iPXE, which gets a DHCP lease and chains to the same boot.ipxe as network boot,
# so the install is identical. The stick holds no key or secret.
# Format the stick first, e.g. on a Mac: diskutil eraseDisk FAT32 PXE MBR /dev/diskN
set -euo pipefail
dir=${1:?usage: usb-stick.sh <mounted FAT32 stick> <PXE server IP[:port]>}
server=${2:?usage: usb-stick.sh <mounted FAT32 stick> <PXE server IP[:port]>}
[[ $server =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(:[0-9]{1,5})?$ ]] || { echo "server must be an IPv4 address[:port]" >&2; exit 1; }
[ -d "$dir" ] || { echo "$dir is not a directory (mount the stick first)" >&2; exit 1; }
real=$(cd "$dir" && pwd -P)
case "$real" in /|/System*|/Users|/home|/usr*|/etc*|/private/etc*) echo "refusing to write to $real" >&2; exit 1;; esac
mkdir -p "$dir/EFI/BOOT"
curl -fsS -o "$dir/EFI/BOOT/BOOTX64.EFI" "http://$server/ipxe.efi"
curl -fsS -o "$dir/autoexec.ipxe" "http://$server/autoexec.ipxe"
echo "stick ready: $dir (EFI/BOOT/BOOTX64.EFI + autoexec.ipxe). Eject it, boot the target from USB with Secure Boot off."
