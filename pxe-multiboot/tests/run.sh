#!/bin/bash
# Tests for the PXE server: the secret check, and a full render of provision.sh in
# a Debian 13 container (no network services started). Needs Docker.
#   tests/run.sh            all tests
#   tests/run.sh validate   only the secret check (no Docker)
#   tests/run.sh fleet      only the fleet mode (tests/fleet.sh)
set -uo pipefail
unset CDPATH
cd "$(dirname "$0")/.." || exit 1
# The fleet mode's static boot set, first boot and accounts, in their own container.
fleet() { docker run --rm -e IN_FLEET_TEST=1 -v "$PWD:/src:ro" debian:trixie bash /src/tests/fleet.sh; }
[ "${1:-}" = fleet ] && { fleet; exit; }
fails=0
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*"; fails=$((fails + 1)); }
has()  { grep -qE -- "$2" "$1" && ok "$3" || bad "$3"; }
hasnt(){ grep -qE -- "$2" "$1" && bad "$3" || ok "$3"; }
# Under the repo: Docker Desktop may not share the system temp dir.
tmp=$(mktemp -d "$PWD/tests/.out.XXXXXX"); trap 'rm -rf "$tmp"' EXIT

# --- validate.sh: no password, hash or Wi-Fi key in what we serve or commit ---
./validate.sh --repo .. >/dev/null 2>&1 && ok "repo has no password, hash or Wi-Fi key" || bad "repo has no password, hash or Wi-Fi key"
printf 'd-i passwd/user-password-crypted password !\nd-i pkgsel/include string wpasupplicant\n# set the password for root here\n  # the password policy lives elsewhere\nrootpw --lock\n' > "$tmp/clean.cfg"
./validate.sh "$tmp/clean.cfg" >/dev/null 2>&1 && ok "a locked password, a locked root, comments and the wpasupplicant package pass" || bad "a locked password, a locked root, comments and the wpasupplicant package pass"
n=0
for line in 'd-i passwd/user-password-crypted password $6$salt$abcdefghijkl' \
            'd-i passwd/user-password password hunter22' \
            'user administrator --password changeme' \
            'user admin --password=changeme' \
            'rootpw hunter2' \
            'rootpw --plaintext hunter2' \
            'd-i netcfg/wireless_wpa string supersecret' \
            'd-i passwd/user-password password hunter22 # comment after' \
            '# rootpw hunter2' \
            'psk=correcthorse' \
            'key-mgmt=wpa-psk' \
            '-----BEGIN OPENSSH PRIVATE KEY-----'; do
  n=$((n + 1)); printf '%s\n' "$line" > "$tmp/bad$n.cfg"
  ./validate.sh "$tmp/bad$n.cfg" >/dev/null 2>&1 && bad "refuses: $line" || ok "refuses: $line"
done
# --- usb-stick.sh: copies the server's ipxe.efi and autoexec.ipxe onto a mounted stick ---
mkdir -p "$tmp/www" "$tmp/stick"
printf 'MZfake-efi' > "$tmp/www/ipxe.efi"; printf '#!ipxe\ndhcp\nchain http://127.0.0.1/boot.ipxe\n' > "$tmp/www/autoexec.ipxe"
if command -v uv >/dev/null; then py="uv run -q python3"; else py=python3; fi
port=$((20000 + RANDOM % 20000))
$py -m http.server "$port" --bind 127.0.0.1 --directory "$tmp/www" >/dev/null 2>&1 & srv=$!
sleep 1
./usb-stick.sh "$tmp/stick" "127.0.0.1:$port" >/dev/null 2>&1 && ok "usb-stick.sh writes the stick" || bad "usb-stick.sh writes the stick"
cmp -s "$tmp/www/ipxe.efi" "$tmp/stick/EFI/BOOT/BOOTX64.EFI" && ok "the stick boots iPXE (EFI/BOOT/BOOTX64.EFI)" || bad "the stick boots iPXE (EFI/BOOT/BOOTX64.EFI)"
printf '#!ipxe\ndhcp\nchain http://127.0.0.1:%s/boot.ipxe\n' "$port" | cmp -s - "$tmp/stick/autoexec.ipxe" && ok "the stick's autoexec.ipxe is written locally and chains to the server" || bad "the stick's autoexec.ipxe is written locally and chains to the server"
sum=$(shasum -a 256 "$tmp/www/ipxe.efi" | cut -d' ' -f1)
rm -rf "$tmp/stick2"; mkdir -p "$tmp/stick2"
USB_IPXE_SHA256=$sum ./usb-stick.sh "$tmp/stick2" "127.0.0.1:$port" >/dev/null 2>&1 && ok "a matching pinned hash is accepted" || bad "a matching pinned hash is accepted"
USB_IPXE_SHA256=$(printf '0%.0s' {1..64}) ./usb-stick.sh "$tmp/stick2" "127.0.0.1:$port" >/dev/null 2>&1 && bad "refuses a loader whose hash does not match" || ok "refuses a loader whose hash does not match"
[ -e "$tmp/stick2/EFI/BOOT/BOOTX64.EFI.part" ] && bad "a refused loader leaves no file" || ok "a refused loader leaves no file"
printf '<html>not found</html>' > "$tmp/www/ipxe.efi"
./usb-stick.sh "$tmp/stick2" "127.0.0.1:$port" >/dev/null 2>&1 && bad "refuses a download that is not an EFI program" || ok "refuses a download that is not an EFI program"
./usb-stick.sh / "127.0.0.1:$port" >/dev/null 2>&1 && bad "refuses to write to /" || ok "refuses to write to /"
./usb-stick.sh "$tmp/stick" 'evil;rm' >/dev/null 2>&1 && bad "refuses a malformed server address" || ok "refuses a malformed server address"
kill $srv 2>/dev/null
[ "${1:-}" = validate ] && { [ $fails = 0 ] && echo PASS || echo "$fails failed"; exit $((fails > 0)); }

# --- render provision.sh in Debian 13 ---
key='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyOnly operator@ci'
docker run --rm -v "$PWD:/src:ro" -v "$tmp:/out" \
  -e SKIP_NETWORK_SERVICES=1 -e PXE_NIC=eth0 -e PRESEED_TPL=/src/preseed.cfg.tpl \
  -e PXE_SSH_KEY="$key" -e PXE_ADMIN_USER=ops -e PXE_LOADER=ipxe -e PXE_DHCP_MODE=full \
  -e PXE_HOSTS='58:47:ca:00:00:03=ci3 58:47:ca:00:00:04=ci4' \
  debian:trixie bash -c '
    apt-get update -qq >/dev/null && apt-get install -qy iproute2 >/dev/null 2>&1
    bash /src/provision.sh > /out/provision.log 2>&1; echo $? > /out/rc
    cp /var/www/pxe/preseed.cfg /var/www/pxe/boot.ipxe /var/www/pxe/autoexec.ipxe /etc/dnsmasq.d/pxe.conf /out/ 2>/dev/null
    cp /srv/tftp/debian-installer/amd64/grub/grub.cfg /out/grub.cfg 2>/dev/null
    grep -c autoexec.ipxe /srv/tftp/ipxe.efi > /out/ipxe-autoexec 2>/dev/null
    [ -L /var/www/pxe/ipxe.efi ] && echo yes > /out/ipxe-served' >/dev/null 2>&1
[ "$(cat "$tmp/rc" 2>/dev/null)" = 0 ] && ok "provision.sh renders in Debian 13" || { bad "provision.sh renders in Debian 13"; tail -20 "$tmp/provision.log"; }
P=$tmp/preseed.cfg B=$tmp/boot.ipxe D=$tmp/pxe.conf G=$tmp/grub.cfg
has   "$B" 'netcfg/choose_interface=\$\{netX/mac\}' "iPXE installs on the NIC that booted (its MAC)"
hasnt "$B" 'enp4s0' "no NIC name is hard-coded (iPXE)"
hasnt "$G" 'enp4s0' "no NIC name is hard-coded (GRUB)"
has   "$G" 'BOOTIF=01-\$\{net_default_mac\}' "GRUB passes the boot MAC"
hasnt "$P" '^d-i netcfg/hostname ' "the DHCP hostname is not overridden"
has   "$P" 'pkgsel/include string .*docker\.io' "Docker is installed"
for pkg in docker-buildx jq nftables gh; do has "$P" "pkgsel/include string .* $pkg( |$)" "installs $pkg"; done
has   "$P" 'partman-auto/method string lvm' "the disk uses LVM"
hasnt "$P" 'choose_recipe select atomic' "no single-volume layout"
has   "$P" 'partman-lvm/device_remove_lvm boolean true' "a reinstall removes the old LVM volumes"
for v in 'root:/' 'home:/home' 'docker:/var/lib/docker' 'rancher:/var/lib/rancher' 'images:/var/lib/cluster-images'; do
  has "$P" "lv_name\{ ${v%%:*} \}.*mountpoint\{ ${v#*:} \}" "${v#*:} has its own volume"
done
hasnt "$P" '^ +[0-9]+ [0-9]+ -1 .*lvmok' "every volume has a maximum, so space stays free in the group"
has   "$P" 'partman-auto-lvm/guided_size string [0-4][0-9]%$' "half the drive stays free for a CI VM, checkpoints and databases"
has   "$P" 'enable fstrim.timer' "the weekly TRIM is on"
has   "$P" 'usermod -aG docker ops' "the admin user is in the docker group"
has   "$P" '/var/lib/systemd/linger/ops' "the admin user lingers (user services start at boot)"
has   "$P" 'PasswordAuthentication no' "ssh is key-only"
has   "$P" 'PermitRootLogin no' "root cannot log in over ssh"
has   "$P" 'passwd/root-login boolean false' "no root password"
has   "$P" "$key" "the operator public key is installed"
has   "$D" '^dhcp-host=58:47:ca:00:00:03,ci3$' "a reserved MAC gets its host name (ci3)"
has   "$D" '^dhcp-host=58:47:ca:00:00:04,ci4$' "a reserved MAC gets its host name (ci4)"
has   "$tmp/autoexec.ipxe" '^chain http://[0-9.]+/boot\.ipxe' "the USB stick chains to the same boot script"
[ -s "$tmp/ipxe-served" ] && ok "ipxe.efi is served for the USB stick" || bad "ipxe.efi is served for the USB stick"
[ "$(cat "$tmp/ipxe-autoexec" 2>/dev/null || echo 0)" -gt 0 ] && ok "Debian's ipxe.efi runs autoexec.ipxe from the stick" || bad "Debian's ipxe.efi runs autoexec.ipxe from the stick"
./validate.sh "$P" >/dev/null 2>&1 && ok "rendered preseed passes the secret check" || bad "rendered preseed passes the secret check"

# A bad PXE_HOSTS entry or a private key instead of a public one stops the render.
for envs in "PXE_HOSTS=58:47:ca:00:00:03=ci3;rm" "PXE_HOSTS=58:47:ca:00:00:03=ci3 58:47:ca:00:00:03=ci4" "PXE_SSH_KEY=-----BEGIN OPENSSH PRIVATE KEY-----"; do
  docker run --rm -v "$PWD:/src:ro" -e SKIP_NETWORK_SERVICES=1 -e PXE_NIC=eth0 -e PRESEED_TPL=/src/preseed.cfg.tpl \
    -e PXE_SSH_KEY="$key" -e PXE_DHCP_MODE=full -e "$envs" debian:trixie bash -c '
      apt-get update -qq >/dev/null && apt-get install -qy iproute2 >/dev/null 2>&1; bash /src/provision.sh' >/dev/null 2>&1 \
    && bad "refuses ${envs%%=*}=${envs#*=}" || ok "refuses ${envs%%=*}"
done

# --- fleet mode (PXE_FLEET=1) ---
fleet || fails=$((fails + 1))

[ $fails = 0 ] && echo PASS || echo "$fails failed"
exit $((fails > 0))
