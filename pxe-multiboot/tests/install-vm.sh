#!/bin/bash
# Real unattended install of the rendered preseed into a throwaway UEFI VM with a 2 TB
# sparse NVMe disk, then boot it and check the volumes. Needs a Linux x86_64 host with
# Docker and /dev/kvm; touches nothing on that host but a Docker container.
#   tests/install-vm.sh           install on a blank disk, boot, check
#   tests/install-vm.sh --twice   then reinstall over the first install and check again
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
if [ "${IN_VM_TEST:-}" != 1 ]; then
  [ -e /dev/kvm ] || { echo "needs /dev/kvm" >&2; exit 2; }
  exec docker run --rm --name pxe-install-vm --device /dev/kvm -e IN_VM_TEST=1 -v "$PWD:/src:ro" \
    debian:trixie bash /src/tests/install-vm.sh "$@"
fi
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -qy --no-install-recommends iproute2 openssh-client python3 \
  qemu-system-x86 qemu-utils ovmf >/dev/null 2>&1 || exit 1
mkdir /t && cd /t || exit 1
ssh-keygen -q -t ed25519 -N '' -f key
SKIP_NETWORK_SERVICES=1 PXE_NIC=eth0 PRESEED_TPL=/src/preseed.cfg.tpl PXE_SSH_KEY="$(cat key.pub)" \
  PXE_ADMIN_USER=ops bash /src/provision.sh > provision.log 2>&1 || { tail -20 provision.log; exit 1; }
boot=/srv/tftp/debian-installer/amd64
cat $boot/initrd.gz $boot/firmware.cpio.gz > initrd
python3 -m http.server 8000 --bind 127.0.0.1 --directory /var/www/pxe > http.log 2>&1 &
truncate -s 2000398934016 disk
cp /usr/share/OVMF/OVMF_VARS_4M.fd vars
vm() { # replaces its shell, so killing the background job kills the VM
  exec qemu-system-x86_64 -enable-kvm -cpu host -smp 8 -m 4096 -display none -no-reboot \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file=vars \
    -drive if=none,id=d,file=disk,format=raw,cache=unsafe,discard=unmap -device nvme,serial=t,drive=d \
    -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22 "$@"
}
fails=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fails=$((fails + 1)); fi; }
round() {
  local start=$SECONDS q out
  timeout 1500 ./qi || { echo "FAIL install did not finish"; tail -c 3000 install.log; exit 1; }
  echo "ok   unattended install finished in $((SECONDS - start)) s"
  vm -serial file:boot.log & q=$!
  s=(ssh -i key -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 ops@127.0.0.1)
  for _ in $(seq 60); do "${s[@]}" true 2>/dev/null && break; sleep 2; done
  "${s[@]}" 'for m in / /home /var/lib/docker /var/lib/rancher /var/lib/cluster-images; do echo "$m $(findmnt -no SOURCE,FSTYPE $m | tr -s " ")"; done
    echo "swap $(lsblk -rno NAME,FSTYPE | grep swap)"; sudo vgs --noheadings --units g --nosuffix -o vg_name,vg_size,vg_free
    sudo lvs --noheadings --units g -o lv_name,lv_size; echo "docker $(docker info --format "{{.DockerRootDir}}")"
    echo "trim $(systemctl is-enabled fstrim.timer)"; echo "failed $(systemctl --failed --no-legend | wc -l)"' > state
  cat state
  for v in '/ root' '/home home' '/var/lib/docker docker' '/var/lib/rancher rancher' '/var/lib/cluster-images images'; do
    is "${v% *} is its own ext4 volume" "$(awk -v m="${v% *}" '$1==m{print $2,$3}' state)" "/dev/mapper/vg0-${v#* } ext4"
  done
  is "swap is its own volume" "$(awk '$1=="swap" && NF==3{print $2,$3}' state)" "vg0-swap swap"
  is "Docker runs on its volume" "$(awk '$1=="docker" && $2 ~ /^\//{print $2}' state)" /var/lib/docker
  is "the weekly TRIM is on" "$(awk '$1=="trim"{print $2}' state)" enabled
  is "no failed service" "$(awk '$1=="failed"{print $2}' state)" 0
  out=$(awk '$1=="vg0"{print ($3/$2 >= 0.25) ? "yes" : "no"}' state)
  is "at least a quarter of the drive is unallocated" "$out" yes
  kill $q; wait $q 2>/dev/null
}
cat > qi <<EOS
#!/bin/bash
$(declare -f vm)
vm -serial file:install.log -kernel $boot/linux -initrd initrd -append "auto=true priority=critical DEBIAN_FRONTEND=text netcfg/get_hostname=ci-test netcfg/get_domain=local passwd/username=ops url=http://10.0.2.2:8000/preseed.cfg console=ttyS0,115200 ---"
EOS
chmod +x qi
round
[ "${1:-}" = --twice ] && { echo "-- reinstall over the first install"; round; }
[ $fails = 0 ] && echo PASS || echo "$fails failed"
exit $((fails > 0))
