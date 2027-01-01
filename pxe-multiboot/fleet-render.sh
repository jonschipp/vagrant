#!/usr/bin/env bash
# PXE_FLEET=1 provision.sh ends up here: render the static boot set of a CI fleet
# into PXE_FLEET_OUT. Any web server can serve the folder as it is; no file holds
# an address. Same inputs, same bytes, so the set is approved by one SHA-256.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "$*" >&2; exit 1; }
sha() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# A public key, without its comment (a comment names a person or a machine).
key() {  # VARIABLE -> "type base64"
  local value=${!1:-} re='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-[a-z0-9]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) +([A-Za-z0-9+/]+=*)( .*)?$'
  case "$value" in *PRIVATE*|*$'\n'*|*\'*) value= ;; esac
  [[ $value =~ $re ]] || die "$1 must be one OpenSSH public key line"
  printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}
enrol=$(key PXE_ENROL_KEY)
agent=$(key PXE_AGENT_KEY)
[ "${enrol#* }" != "${agent#* }" ] || die "PXE_ENROL_KEY and PXE_AGENT_KEY must be different keys"
disk=${PXE_DISK:-/dev/nvme0n1}
prefix=${PXE_HOSTNAME_PREFIX:-ci-runner}
[[ $disk =~ ^/dev/[A-Za-z0-9/_-]+$ ]] || die "PXE_DISK must be a device path"
[[ $prefix =~ ^[a-z][a-z0-9-]{0,40}$ ]] || die "PXE_HOSTNAME_PREFIX must be a lowercase host name"
out=${PXE_FLEET_OUT:?set it to the folder to render into}
out=${out%/}
if [ -e "$out" ]; then
  [ -d "$out" ] && [ -z "$(ls -A "$out")" ] || die "PXE_FLEET_OUT must be a new or empty folder"
fi
cache=${PXE_FLEET_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/pxe-fleet}
mkdir -p "$cache" "$(dirname "$out")"

input() {  # name -> path of the copy that matches its pin in fleet/inputs
  local s n u f sum='' url='' fallback='' file
  while read -r s n u f; do
    if [ "$n" = "$1" ]; then sum=$s url=$u fallback=$f; fi
  done < "$here/fleet/inputs"
  [ -n "$sum" ] || die "fleet/inputs does not pin $1"
  file=$cache/$sum.$1
  if [ ! -f "$file" ]; then
    for u in "$url" "$fallback"; do
      [ "$u" = - ] && continue
      echo "==> fetching $u" >&2
      if curl -fsSL --proto '=https' -o "$file.part" "$u"; then mv "$file.part" "$file"; break; fi
      rm -f "$file.part"
    done
    [ -f "$file" ] || die "could not fetch $1"
  fi
  if [ "$(sha "$file" | cut -d' ' -f1)" != "$sum" ]; then
    rm -f "$file"
    die "$1 does not match its pinned SHA-256"
  fi
  echo "$file"
}
netboot=$(input netboot.tar.gz)
firmware=$(input firmware.cpio.gz)
deb=$(input ipxe.deb)

umask 022
work=$(mktemp -d)
set_dir=$(mktemp -d "$out.XXXXXX")
trap 'rm -rf "$work" "$set_dir"' EXIT
mkdir -p "$set_dir/d-i" "$set_dir/first-boot" "$work/netboot" "$work/deb"

tar -xzf "$netboot" -C "$work/netboot"
cp "$work/netboot/debian-installer/amd64/linux" "$work/netboot/debian-installer/amd64/initrd.gz" "$set_dir/d-i/"
cp "$firmware" "$set_dir/d-i/firmware.cpio.gz"
if command -v dpkg-deb >/dev/null; then
  dpkg-deb --fsys-tarfile "$deb" | tar -x -C "$work/deb"
else
  ar p "$deb" data.tar.xz | tar -xJ -C "$work/deb"
fi
cp "$work/deb/usr/lib/ipxe/ipxe-amd64.efi" "$set_dir/ipxe.efi"

esc() { printf '%s' "$1" | sed -e 's/[\/&|]/\\&/g'; }
fill() { sed -e "s|@@HOSTNAME_PREFIX@@|$prefix|g" -e "s|@@DISK@@|$(esc "$disk")|g" -e "s|@@ADMIN_USER@@|ci|g"; }
fill < "$here/fleet/boot.ipxe.tpl" > "$set_dir/boot.ipxe"
# The normal preseed (same disk layout and packages), with python3 for the enrolment
# kit, the one-disk check and the fleet's post-install.
{ sed -e '/^# Post-install/,$d' -e '/^d-i partman\/early_command /d' -e 's|^d-i pkgsel/include string |&python3 |' "$here/preseed.cfg.tpl"
  cat "$here/fleet/early.cfg.tpl" "$here/fleet/late.cfg.tpl"; } | fill > "$set_dir/preseed.cfg"
cp "$here/fleet/setup" "$here/fleet/ctk-announce" "$here/fleet/ctk-announce.service" "$set_dir/first-boot/"
printf '%s\n' "$enrol" > "$set_dir/first-boot/ctk-enrol.pub"
printf '%s\n' "$agent" > "$set_dir/first-boot/agent.pub"

find "$set_dir" -type d -exec chmod 755 {} +
find "$set_dir" -type f -exec chmod 644 {} +
bash "$here/validate.sh" --set "$set_dir" >&2

list=$(cd "$set_dir" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)
# shellcheck disable=SC2086  # the names are fixed above and hold no spaces
sums=$(cd "$set_dir" && for f in $list; do sha "$f"; done)
if [ -d "$out" ]; then rmdir "$out"; fi
mv "$set_dir" "$out"
printf '%s\n' "$sums"
echo "boot_sha256 $(printf '%s\n' "$sums" | sha | cut -d' ' -f1)"
echo "rendered into $out"
