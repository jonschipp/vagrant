#!/bin/bash
# Real unattended install of the rendered preseed into a throwaway UEFI VM with a 2 TB
# sparse NVMe disk, then boot it and check the volumes. Needs a Linux x86_64 host with
# Docker and /dev/kvm; touches nothing on that host but a Docker container.
#   tests/install-vm.sh           install on a blank disk, boot, check
#   tests/install-vm.sh --twice   then reinstall over the first install and check again
#   tests/install-vm.sh --fleet   the fleet set (real pinned inputs, ~500 MB) booted through
#                                 its ipxe.efi: no key press leaves the disk alone, I installs;
#                                 then the code on the console, the announcement, the accounts
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
if [ "${IN_VM_TEST:-}" != 1 ]; then
  [ -e /dev/kvm ] || { echo "needs /dev/kvm" >&2; exit 2; }
  exec docker run --rm --name pxe-install-vm --device /dev/kvm -e IN_VM_TEST=1 -v "$PWD:/src:ro" \
    debian:trixie bash /src/tests/install-vm.sh "$@"
fi
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -qy --no-install-recommends ca-certificates curl iproute2 \
  openssh-client python3 qemu-system-x86 qemu-utils ovmf >/dev/null 2>&1 || exit 1
mkdir /t && cd /t || exit 1
truncate -s 2000398934016 disk
cp /usr/share/OVMF/OVMF_VARS_4M.fd vars
nic=   # extra -nic options
vm() { # replaces its shell, so killing the background job kills the VM
  exec qemu-system-x86_64 -enable-kvm -cpu host -smp 8 -m 4096 -display none -no-reboot \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file=vars \
    -drive if=none,id=d,file=disk,format=raw,cache=unsafe,discard=unmap -device nvme,serial=t,drive=d \
    -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22$nic" "$@"
}
fails=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }
finish() { [ $fails = 0 ] && echo PASS || echo "$fails failed"; exit $((fails > 0)); }
volumes() {  # ssh command (the login needs sudo)
  "$@" 'for m in / /home /var/lib/docker /var/lib/rancher /var/lib/cluster-images; do echo "$m $(findmnt -no SOURCE,FSTYPE $m | tr -s " ")"; done
    echo "swap $(lsblk -rno NAME,FSTYPE | grep swap)"; sudo vgs --noheadings --units g --nosuffix -o vg_name,vg_size,vg_free
    sudo lvs --noheadings --units g -o lv_name,lv_size; echo "docker $(sudo docker info --format "{{.DockerRootDir}}")"
    echo "trim $(systemctl is-enabled fstrim.timer)"; echo "failed $(systemctl --failed --no-legend | wc -l)"' > state
  cat state
  for v in '/ root' '/home home' '/var/lib/docker docker' '/var/lib/rancher rancher' '/var/lib/cluster-images images'; do
    is "${v% *} is its own ext4 volume" "$(awk -v m="${v% *}" '$1==m{print $2,$3}' state)" "/dev/mapper/vg0-${v#* } ext4"
  done
  is "swap is its own volume" "$(awk '$1=="swap" && NF==3{print $2,$3}' state)" "vg0-swap swap"
  is "Docker runs on its volume" "$(awk '$1=="docker" && $2 ~ /^\//{print $2}' state)" /var/lib/docker
  is "the weekly TRIM is on" "$(awk '$1=="trim"{print $2}' state)" enabled
  is "no failed service" "$(awk '$1=="failed"{print $2}' state)" 0
  is "at least a quarter of the drive is unallocated" "$(awk '$1=="vg0"{print ($3/$2 >= 0.25) ? "yes" : "no"}' state)" yes
}

# --- fleet mode: the static set, booted the way a real box boots it -------
wait_for() {  # tries command...   (2 s apart)
  local _
  for _ in $(seq "$1"); do "${@:2}" >/dev/null 2>&1 && return 0; sleep 2; done
  return 1
}
gone() { ! kill -0 "$1" 2>/dev/null; }
pxe() {  # serial-log: firmware starts ipxe.efi from a small disk, DHCP names boot.ipxe
  nic=,bootfile=http://10.0.2.2:8480/boot.ipxe
  vm -drive if=none,id=esp,format=raw,file=fat:rw:esp -device virtio-blk-pci,drive=esp,bootindex=0 \
    -monitor unix:mon,server,nowait -serial "file:$1"
}
press() {  # key, on the VM's keyboard
  python3 -I -c 'import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect("mon"); s.sendall(f"sendkey {sys.argv[1]}\n".encode()); time.sleep(1)' "$1"
}
as() {  # key user command...
  local key=$1 user=$2; shift 2
  ssh -i "$key" -p 2222 -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile=/t/known -o LogLevel=ERROR -o ConnectTimeout=5 "$user@127.0.0.1" "$@"
}
refused() { as "$@" true >/dev/null 2>&1; is "ssh: the $1 key does not open $2" $? 255; }
fleet_test() {
  local q code facts
  ssh-keygen -q -t ed25519 -N '' -f enrol
  ssh-keygen -q -t ed25519 -N '' -f agent
  PXE_FLEET=1 PXE_FLEET_OUT=/t/set PXE_ENROL_KEY="$(cat enrol.pub)" PXE_AGENT_KEY="$(cat agent.pub)" \
    bash /src/provision.sh > render.log 2>&1 || { tail -20 render.log; exit 1; }
  cat render.log
  # QEMU's NAT: the guest is 10.0.2.15 and reaches this loopback as 10.0.2.2.
  python3 -I /src/tests/receiver.py 8480 /t/set /t/announce.log ok 127.0.0.1 10.0.2.15 > receiver.log 2>&1 &
  mkdir -p esp/EFI/BOOT && cp set/ipxe.efi esp/EFI/BOOT/BOOTX64.EFI
  cp vars vars.new

  pxe nokey.log & q=$!
  wait_for 90 grep -aq 'Press I to erase' nokey.log; is "iPXE found boot.ipxe and asks for a key" $? 0
  sleep 90
  is "no key press fetches no installer" "$(grep -c '/d-i/' announce.log)" 0
  is "no key press leaves the disk blank" "$(du -k disk | cut -f1)" 0
  grep -aqE 'UEFI Interactive Shell|Shell>' nokey.log; is "and boot goes on to the next device" $? 0
  kill $q; wait $q 2>/dev/null

  cp vars.new vars
  pxe ipxe.log & q=$!
  wait_for 90 grep -aq 'Press I to erase' ipxe.log || { echo "FAIL no prompt"; exit 1; }
  press i
  wait_for 900 gone $q || { echo "FAIL install did not finish"; tail -20 announce.log | cut -c1-200; exit 1; }
  wait $q 2>/dev/null
  echo "ok   unattended install through iPXE finished"

  nic=
  vm -serial file:boot.log & q=$!
  wait_for 150 grep -q '"problem": null' announce.log || { echo "FAIL no good announcement"; tail -5 announce.log | cut -c1-300; exit 1; }
  echo "ok   the announcement arrives, signed, and meets the contract"
  facts=$(python3 -I - <<'EOF'
import base64, hashlib, json
line = next(l for l in map(json.loads, open("/t/announce.log")) if l["method"] == "POST" and l["problem"] is None)
body = json.loads(json.loads(line["body"])["body"])
digest = base64.b32encode(hashlib.sha256(base64.b64decode(body["host_key"].split()[1])).digest()).decode()
open("/t/code", "w").write("-".join((digest[:4], digest[4:8], digest[8:12])))
open("/t/known", "w").write(f'[127.0.0.1]:2222 {body["host_key"]}\n')
print(body["threads"], body["mem_gib"], body["disk_gib"], len(body["macs"]), body["address"])
EOF
)
  is "threads, memory, disk, MACs and address are the machine's" "$facts" "8 4 1863 1 10.0.2.15"
  code=$(cat code)
  # The known_hosts line is the announced key, so a login proves it is the real one.
  wait_for 60 as enrol ctk-enrol true; is "the service's key opens ctk-enrol on the announced host key" $? 0
  is "the console shows this machine's code" \
    "$(as enrol ctk-enrol sudo cat /dev/vcs1 | grep -aoE 'Code: [A-Z2-7-]{14}' | head -n1)" "Code: $code"

  is "ci is in docker, not sudo" "$(as enrol ctk-enrol id -nG ci)" "ci docker"
  is "ctk-enrol has its own group only" "$(as enrol ctk-enrol id -nG)" ctk-enrol
  is "agent has its own group only" "$(as agent agent id -nG)" agent
  as enrol ctk-enrol sudo -n true; is "ctk-enrol has sudo without a password" $? 0
  as agent agent sudo -n true >/dev/null 2>&1; is "agent has no sudo" $? 1
  as agent agent docker ps >/dev/null 2>&1; is "agent cannot use docker" $? 1
  is "ci has no sudo" "$(as enrol ctk-enrol sudo -l -U ci | grep -c 'not allowed')" 1
  is "ci lingers" "$(as enrol ctk-enrol loginctl show-user ci -p Linger --value)" yes
  refused enrol ci
  refused agent ci
  refused enrol root
  refused agent ctk-enrol
  refused enrol agent
  is "password and root login are off" "$(as enrol ctk-enrol 'sudo sshd -T' |
    grep -cxE '(passwordauthentication|kbdinteractiveauthentication|permitrootlogin) no')" 3
  is "/etc/ctk-fleet is root's" "$(as enrol ctk-enrol stat -c '"%U %a"' /etc/ctk-fleet)" "root 755"
  is "the host name carries the MAC suffix" "$(as enrol ctk-enrol hostname)" ci-runner-3456
  volumes as enrol ctk-enrol

  as enrol ctk-enrol sudo touch /etc/ctk-fleet/enrolled
  sleep 15
  is "enrolled: the announcer is disabled" "$(as enrol ctk-enrol systemctl is-enabled ctk-announce)" disabled
  is "enrolled: and stopped" "$(as enrol ctk-enrol systemctl is-active ctk-announce)" inactive
  is "enrolled: the code is off the console" "$(as enrol ctk-enrol sudo cat /dev/vcs1 | grep -ac 'Code: ')" 0
  kill $q; wait $q 2>/dev/null
}
[ "${1:-}" = --fleet ] && { fleet_test; finish; }

ssh-keygen -q -t ed25519 -N '' -f key
SKIP_NETWORK_SERVICES=1 PXE_NIC=eth0 PRESEED_TPL=/src/preseed.cfg.tpl PXE_SSH_KEY="$(cat key.pub)" \
  PXE_ADMIN_USER=ops bash /src/provision.sh > provision.log 2>&1 || { tail -20 provision.log; exit 1; }
boot=/srv/tftp/debian-installer/amd64
cat $boot/initrd.gz $boot/firmware.cpio.gz > initrd
python3 -m http.server 8000 --bind 127.0.0.1 --directory /var/www/pxe > http.log 2>&1 &
round() {
  local start=$SECONDS q
  timeout 1500 ./qi || { echo "FAIL install did not finish"; tail -c 3000 install.log; exit 1; }
  echo "ok   unattended install finished in $((SECONDS - start)) s"
  vm -serial file:boot.log & q=$!
  s=(ssh -i key -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 ops@127.0.0.1)
  for _ in $(seq 60); do "${s[@]}" true 2>/dev/null && break; sleep 2; done
  volumes "${s[@]}"
  kill $q; wait $q 2>/dev/null
}
cat > qi <<EOS
#!/bin/bash
nic=
$(declare -f vm)
vm -serial file:install.log -kernel $boot/linux -initrd initrd -append "auto=true priority=critical DEBIAN_FRONTEND=text netcfg/get_hostname=ci-test netcfg/get_domain=local passwd/username=ops url=http://10.0.2.2:8000/preseed.cfg console=ttyS0,115200 ---"
EOS
chmod +x qi
round
[ "${1:-}" = --twice ] && { echo "-- reinstall over the first install"; round; }
finish
