#!/bin/bash
# Make a USB boot stick for a machine whose firmware PXE does not work.
#   usb-stick.sh <mounted FAT32 stick> <PXE server IP[:port]>
# Copies the running PXE server's ipxe.efi to EFI/BOOT/BOOTX64.EFI and writes an
# autoexec.ipxe (made here, not downloaded) to the stick's root. The download is
# plain HTTP on the install LAN, like network boot itself; it must be an EFI program,
# its sha256 is printed to compare with `sha256sum /srv/tftp/ipxe.efi` on the VM, and
# USB_IPXE_SHA256=<hex> refuses anything else. Booting the stick (Secure Boot off) runs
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
want=${USB_IPXE_SHA256:-}
[ -z "$want" ] || [[ $want =~ ^[0-9a-fA-F]{64}$ ]] || { echo "USB_IPXE_SHA256 must be 64 hex digits" >&2; exit 1; }
mkdir -p "$dir/EFI/BOOT"
part="$dir/EFI/BOOT/BOOTX64.EFI.part"; trap 'rm -f "$part"' EXIT
curl -fsS --connect-timeout 10 --max-time 120 -o "$part" "http://$server/ipxe.efi"
[ "$(head -c 2 "$part")" = MZ ] || { echo "http://$server/ipxe.efi is not an EFI program" >&2; exit 1; }
got=$(shasum -a 256 "$part" 2>/dev/null || sha256sum "$part"); got=${got%% *}
if [ -n "$want" ] && [ "$got" != "$(printf '%s' "$want" | tr 'A-F' 'a-f')" ]; then
  echo "ipxe.efi sha256 $got does not match USB_IPXE_SHA256" >&2; exit 1
fi
mv "$part" "$dir/EFI/BOOT/BOOTX64.EFI"
printf '#!ipxe\ndhcp\nchain http://%s/boot.ipxe\n' "$server" > "$dir/autoexec.ipxe"
echo "ipxe.efi sha256 $got (compare: sha256sum /srv/tftp/ipxe.efi on the PXE VM, or the ipxe.efi line a fleet render printed)"
echo "stick ready: $dir (EFI/BOOT/BOOTX64.EFI + autoexec.ipxe). Eject it, boot the target from USB with Secure Boot off."
