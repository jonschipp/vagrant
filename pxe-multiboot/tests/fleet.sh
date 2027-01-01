#!/usr/bin/env bash
# Fleet mode (PXE_FLEET=1): the static boot set, the first-boot announcement and
# the three accounts. Runs as root in a throwaway Debian 13 container:
#   tests/run.sh fleet
# The network inputs are small stand-ins here; tests/install-vm.sh --fleet uses
# the real ones.
set -uo pipefail
[ "${IN_FLEET_TEST:-}" = 1 ] || { echo "run via tests/run.sh fleet" >&2; exit 1; }

export DEBIAN_FRONTEND=noninteractive
{ apt-get -qq update && apt-get -qq install -y --no-install-recommends \
    busybox curl iproute2 openssh-client openssh-server openssl python3 sudo; } >/tmp/apt.log 2>&1 \
  || { tail -20 /tmp/apt.log; exit 1; }

fails=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { local d=$1; shift; if "$@" >/tmp/out 2>&1; then ok "$d"; else bad "$d"; head -20 /tmp/out; fi; }
deny()  { local d=$1; shift; if "$@" >/tmp/out 2>&1; then bad "$d"; else ok "$d"; fi; }
same()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', want '$3'"; fi; }
until_ok() { local _; for _ in $(seq 1 100); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }

mkdir -p /t/src /t/cache /t/inputs /t/stubs
cd /t || exit 1
for f in provision.sh preseed.cfg.tpl validate.sh fleet-render.sh fleet; do
  [ -e "/src/$f" ] && cp -r "/src/$f" /t/src/
done

# --- stand-in inputs, pinned the way the real ones are --------------------
mkdir -p inputs/netboot/debian-installer/amd64 inputs/deb/DEBIAN inputs/deb/usr/lib/ipxe
echo "stand-in kernel" > inputs/netboot/debian-installer/amd64/linux
echo "stand-in initrd" > inputs/netboot/debian-installer/amd64/initrd.gz
tar -czf inputs/netboot.tar.gz -C inputs/netboot ./debian-installer
echo "stand-in firmware" > inputs/firmware.cpio.gz
printf 'MZ stand-in ipxe\n' > inputs/deb/usr/lib/ipxe/ipxe-amd64.efi
printf 'Package: ipxe\nVersion: 1\nArchitecture: all\nMaintainer: nobody\nDescription: stand-in\n' \
  > inputs/deb/DEBIAN/control
dpkg-deb --root-owner-group --build inputs/deb inputs/ipxe.deb >/dev/null
: > src/fleet.inputs.new
for name in netboot.tar.gz firmware.cpio.gz ipxe.deb; do
  sum=$(sha256sum "inputs/$name" | cut -d' ' -f1)
  cp "inputs/$name" "cache/$sum.$name"
  echo "$sum $name http://127.0.0.1:9/$name -" >> src/fleet.inputs.new
done
mkdir -p src/fleet
mv src/fleet.inputs.new src/fleet/inputs

ssh-keygen -q -t ed25519 -N '' -C 'enrol-comment@host.lan' -f enrol
ssh-keygen -q -t ed25519 -N '' -C 'agent-comment' -f agent
E=$(cat enrol.pub) A=$(cat agent.pub)

render() {  # OUTDIR [VAR=value...]
  local out=$1; shift
  env PXE_FLEET=1 PXE_FLEET_OUT="$out" PXE_FLEET_CACHE=/t/cache \
    PXE_ENROL_KEY="$E" PXE_AGENT_KEY="$A" "$@" bash /t/src/provision.sh
}

# --- the static set -------------------------------------------------------
check "the fleet set renders with no network" render /t/a
render /t/b >render-b.log 2>&1
render /t/c >render-c.log 2>&1
digest=$(sed -n 's/^boot_sha256 //p' render-b.log)
check "a render prints one boot_sha256" grep -qxE 'boot_sha256 [0-9a-f]{64}' render-b.log
same "two renders give one digest" "$(sed -n 's/^boot_sha256 //p' render-c.log)" "$digest"
check "two renders give the same files" diff -r /t/b /t/c
same "the digest is SHA-256 over the sorted sha256sum lines" \
  "$( (cd /t/b && find . -type f -printf '%P\n' | LC_ALL=C sort | xargs sha256sum) | sha256sum | cut -d' ' -f1)" "$digest"
same "the set is exactly these files" "$(cd /t/a && find . -type f -printf '%P\n' | LC_ALL=C sort | tr '\n' ' ')" \
  "boot.ipxe d-i/firmware.cpio.gz d-i/initrd.gz d-i/linux first-boot/agent.pub first-boot/ctk-announce first-boot/ctk-announce.service first-boot/ctk-enrol.pub first-boot/setup ipxe.efi preseed.cfg "
same "the set holds plain files only" "$(find /t/a ! -type f ! -type d)" ""
same "files are readable by the server that serves them" "$(find /t/a -type f ! -perm 644; find /t/a -type d ! -perm 755)" ""
check "ipxe.efi is the pinned one" cmp /t/a/ipxe.efi inputs/deb/usr/lib/ipxe/ipxe-amd64.efi
check "the kernel is the pinned one" cmp /t/a/d-i/linux inputs/netboot/debian-installer/amd64/linux
deny "no key comment reaches the set" grep -rqE 'enrol-comment|agent-comment' /t/a
check "validate.sh --set passes the set" bash /t/src/validate.sh --set /t/a
for leak in 'server=192.0.2.10' 'url=http://boot.example.org/preseed.cfg' 'host=box.lan' 'mac=52:54:00:12:34:56' \
            'git clone git@github.com:owner/name.git' 'from https://gitlab.com/owner/name' \
            '-----BEGIN OPENSSH PRIVATE KEY-----' 'rootpw hunter2'; do
  rm -rf /t/leak && cp -r /t/a /t/leak && printf '%s\n' "$leak" >> /t/leak/first-boot/setup
  deny "validate.sh --set refuses: $leak" bash /t/src/validate.sh --set /t/leak
done

# --- the boot menu --------------------------------------------------------
B=/t/a/boot.ipxe
check "one key press is asked for, 60 s, else the next boot device" grep -qxF \
  'prompt --key i --timeout 60000 Press I to ERASE /dev/nvme0n1 in this machine and install a CI machine || goto next_device' "$B"
same "no key press boots from disk" "$(sed -n '/^:next_device$/,$p' "$B" | tr '\n' ' ')" ":next_device exit 1 "
same "nothing loads before the key press" \
  "$(sed -n '1,/^prompt /p' "$B" | grep -cE '^(kernel|initrd|boot|chain)')" 0
check "the installer finds its preseed beside the script" grep -qF ' url=${cwduri}preseed.cfg ' "$B"
same "kernel and initrds load beside the script" \
  "$(grep -cE '^(kernel|initrd --name [a-z.]+) \$\{cwduri\}d-i/' "$B")" 3
check "the installer uses the NIC iPXE booted from" grep -qF 'netcfg/choose_interface=${netX/mac} ' "$B"
check "the account is named on the kernel line" grep -qF ' passwd/username=ci ' "$B"

P=/t/a/preseed.cfg
check "the admin account is ci" grep -qE '^d-i +passwd/username +string +ci$' "$P"
check "ci has no password" grep -qE '^d-i +passwd/user-password-crypted +password +!$' "$P"
deny "no wifi, login key or placeholder in the fleet preseed" grep -qE '^[^#].*(wifi\.sh|authorized_keys|@@)' "$P"
# What the enrolment kit runs on the box (bash and tar are always there; visudo comes with sudo).
for p in sudo git python3; do
  check "the fleet preseed installs $p" grep -qE "^d-i pkgsel/include string (.* )?$p( |\$)" "$P"
done
partman() { sed -n '/^d-i partman-auto\/disk/,/^d-i partman-basicfilesystems\/no_swap/p' "$1"; }
same "the disk layout is the normal one" "$(partman "$P")" \
  "$(partman /t/src/preseed.cfg.tpl | sed 's|@@DISK@@|/dev/nvme0n1|g')"

# --- one disk, or nothing is erased ---------------------------------------
same "one disk check, and it is the fleet's" "$(grep -c '^d-i partman/early_command ' "$P")" 1
sed -n '/^d-i partman\/early_command string/,/debconf-set/p' "$P" \
  | sed -e '1s/^d-i partman\/early_command string *//' -e ':a' -e '/\\$/{N;s/\\\n//;ta' -e '}' \
  | sed -e 's|/sys/block|/t/block|g' -e 's|/usr/share/debconf/confmodule|/t/confmodule|g' -e 's|/tmp/one-disk|/t/one-disk|g' -e 's|"/dev/nvme0n1" \]|"/t/nvme0n1" ]|' > early.sh
printf '#!/bin/sh\necho "$*" > /t/chosen\n' > stubs/debconf-set
printf '#!/bin/sh\ncp "$2" /t/loaded\n' > stubs/debconf-loadtemplate
printf 'db_fset() { :; }\ndb_input() { echo "$*" >> /t/shown; }\ndb_go() { :; }\n' > confmodule
chmod +x stubs/debconf-set stubs/debconf-loadtemplate
mknod /t/nvme0n1 b 7 0 2>/dev/null || cp -a /dev/loop0 /t/nvme0n1
disk() {  # name removable size [hidden]
  mkdir -p "block/$1/device"; echo "$2" > "block/$1/removable"; echo "$3" > "block/$1/size"; [ -z "${4:-}" ] || echo "$4" > "block/$1/hidden"
}
chosen() { rm -f chosen shown loaded; PATH=/t/stubs:$PATH timeout 2 sh early.sh; test -e chosen; }
rm -rf block; disk nvme0n1 0 2000000; disk sda 1 60000; disk nvme0c0n1 0 2000000 1; disk sdb 0 0; mkdir -p block/loop0
check "one disk beside a stick, an empty reader and a second path: it is used" chosen
same "by name" "$(cat chosen)" "partman-auto/disk /dev/nvme0n1"
disk nvme1n1 0 4000000
deny "with two disks nothing is chosen" chosen
check "and a message says so" sh -c "grep -qx 'critical ctk/one-disk' shown && grep -qx 'Description: Nothing was erased' loaded && grep -q 'exactly one fixed disk, .*nvme0n1. It has 2.' loaded"
same "every line of the message is one debconf reads" "$(grep -vcE '^(Template|Type|Description): | ' loaded)" 0
rm -rf block; disk sda 0 2000000; rm -f /t/nvme0n1
deny "with one disk of another name nothing is chosen" chosen

# --- refusals -------------------------------------------------------------
refused() {  # description VAR=value...
  local d=$1; shift
  rm -rf /t/no
  if render /t/no "$@" >/tmp/out 2>&1; then bad "$d"
  elif [ -e /t/no ] || grep -qE 'No such file|not found' /tmp/out; then bad "$d"; head -5 /tmp/out
  else ok "$d"; fi
}
refused "no enrolment key, no set" PXE_ENROL_KEY=
refused "no agents key, no set" PXE_AGENT_KEY=
refused "a private key is refused" PXE_ENROL_KEY="$(cat enrol)"
refused "two key lines are refused" PXE_AGENT_KEY="$A
$E"
refused "a quote in a key is refused" PXE_AGENT_KEY="$A'x"
refused "text that is no key is refused" PXE_ENROL_KEY="hello world"
refused "one key for both accounts is refused" PXE_AGENT_KEY="${E% *} other-comment"
refused "a disk with shell text is refused" PXE_DISK='/dev/sda;reboot'
refused "a hostname prefix with a space is refused" PXE_HOSTNAME_PREFIX='ci runner'
mkdir -p /t/full && echo keep > /t/full/mine
deny "a folder with files in it is refused" render /t/full
same "and left as it was" "$(ls -A /t/full)" mine
cp -r /t/cache /t/damaged && echo x >> /t/damaged/*.firmware.cpio.gz
deny "a damaged input is refused" render /t/no2 PXE_FLEET_CACHE=/t/damaged
deny "and nothing is rendered" test -e /t/no2

# --- the code -------------------------------------------------------------
announce=/t/src/fleet/ctk-announce
while read -r blob want; do
  echo "ssh-ed25519 $blob root@box" > vec.pub
  same "code for ${blob: -8}" "$(sh "$announce" code vec.pub 2>&1)" "$want"
done <<'EOF'
AAAAC3NzaC1lZDI1NTE5AAAAIPu+yzKKosgoo9RFiDtmfAnxM7fkg67QCFXZZlhY66PT XS2Z-4RIR-SEZH
AAAAC3NzaC1lZDI1NTE5AAAAINVjK3MiZq8MSZQGC280QiZVjeCTpn99evnZSp/m30+1 QADV-PZYL-OKVM
AAAAC3NzaC1lZDI1NTE5AAAAIHKBluwmfaqJdH7Tt2sVgnUKdgqfQO8ptVsEs4STIFJS TW4T-ALOX-BWA2
AAAAC3NzaC1lZDI1NTE5AAAAIG0vp1YEi8s1dGCKmvzkiXnqybj8tc9/9zoaDZuqoRCo NP57-QHJU-ZRMI
AAAAC3NzaC1lZDI1NTE5AAAAIL+MP1OVYKfPRnQVgGijPgwHEa1I2DYe2WkKDHqO7hzF TRCY-TIRF-YHDF
EOF
ssh-keygen -q -t rsa -b 2048 -N '' -f rsa
deny "an RSA key gives no code" sh "$announce" code rsa.pub

# --- the announcement, for real -------------------------------------------
cat > stubs/systemctl <<'EOF'
#!/bin/sh
echo "$*" >> /t/systemctl.log
EOF
chmod +x stubs/systemctl
ssh-keygen -q -t ed25519 -N '' -C 'root@box' -f hostkey
code=$(sh "$announce" code hostkey.pub)
esc=$(printf '\033')
start_announce() {  # server-name
  rm -rf fleet console systemctl.log && mkdir fleet && echo "$1" > fleet/announce-server
  PATH=/t/stubs:$PATH CTK_FLEET_DIR=/t/fleet CTK_CONSOLE=/t/console CTK_HOST_KEY=/t/hostkey.pub \
    CTK_INTERVAL=1 sh "$announce" 2>announce.err &
  pid=$!
}
stop() { kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }
receive() {  # mode log
  python3 -I /src/tests/receiver.py 8480 /t/a "/t/$2" "$1" & rpid=$!
  until_ok curl -s -o /dev/null http://127.0.0.1:8480/boot.ipxe
}
posts() { grep -c '"method": "POST"' "$1" 2>/dev/null; }
posted() { [ "$(posts "$1")" -ge "$2" ]; }

start_announce 127.0.0.1
check "the code shows with no server to reach" until_ok grep -qF "Code: $code" console
check "one line says what to do with it" grep -qF 'Type this code on the CI machines page' console
same "the code is also drawn large, three rows of five lines" "$(grep -c "$esc\[7m" console)" 15
same "it fits an 80x25 screen" "$(sed "s/$esc\[[0-9;]*[A-Za-z]//g" console | head -25 \
  | awk 'length > 79 {long++} END {print long + 0}')" 0
: > console
check "it redraws what scrolled over it" until_ok grep -qF "Code: $code" console
receive ok ok.log
check "it keeps announcing" until_ok posted ok.log 3
same "every body meets the contract, signature included" "$(grep '"POST"' ok.log | grep -vc '"problem": null')" 0
# Again here, against the key this box really has, not the one the body names.
python3 -I - <<'EOF'
import json
line = next(line for line in map(json.loads, open("/t/ok.log")) if line["method"] == "POST")
envelope = json.loads(line["body"])
open("/t/sent.body", "w").write(envelope["body"])
open("/t/sent.sig", "w").write(envelope["sig"])
EOF
echo "box $(cut -d' ' -f1,2 hostkey.pub)" > signers
verify() { ssh-keygen -Y verify -f signers -I box -n ctk-ci-announce -s sent.sig; }
check "ssh-keygen verifies it with this box's host key" verify < sent.body
sed 's/"v":1/"v":2/' sent.body > changed.body
deny "and not for a changed body" verify < changed.body
python3 -I - > facts.txt 2>&1 <<'EOF'
import json, os, pathlib
body = json.load(open("/t/sent.body"))
key = pathlib.Path("/t/hostkey.pub").read_text().split()
kib = int(next(l for l in open("/proc/meminfo") if l.startswith("MemTotal:")).split()[1])
here = {p.joinpath("address").read_text().strip() for p in pathlib.Path("/sys/class/net").iterdir()
        if p.joinpath("address").is_file()}
for name, good in (
    ("v", body["v"] == 1),
    ("host_key", body["host_key"] == f"{key[0]} {key[1]}"),
    ("boot_id", body["boot_id"] == pathlib.Path("/proc/sys/kernel/random/boot_id").read_text().strip()),
    ("threads", body["threads"] == os.cpu_count()),
    ("mem_gib", body["mem_gib"] == max(1, (kib + 524288) // 1048576)),
    ("macs", bool(body["macs"]) and set(body["macs"]) <= here),
    ("address", body["address"] == "127.0.0.1"),
):
    print("ok" if good else "FAIL", "the body's", name, "is this machine's")
EOF
cat facts.txt
same "the body describes this machine" "$(grep -c '^ok ' facts.txt)" 7
cp hostkey hostkey.was; cp hostkey.pub hostkey.pub.was
ssh-keygen -q -t ed25519 -N '' -C 'root@box' -f newkey; cp newkey hostkey; cp newkey.pub hostkey.pub
check "a changed host key changes the code on the screen" until_ok grep -qF "Code: $(sh "$announce" code newkey.pub)" console
cp hostkey.was hostkey; cp hostkey.pub.was hostkey.pub
check "and back" until_ok grep -qF "Code: $code" console
touch fleet/enrolled
if until_ok sh -c "! kill -0 $pid 2>/dev/null"; then
  wait "$pid"; same "it exits once enrolled" $? 0
else bad "it exits once enrolled"; stop "$pid"; fi
deny "and clears the code off the screen" grep -qF "Code: " console
check "and disables itself" grep -qx 'disable ctk-announce.service' systemctl.log
stop "$rpid"

receive redirect redirect.log; start_announce 127.0.0.1
check "a redirect answer is just a status" until_ok posted redirect.log 2
deny "and is not followed" grep -q stolen <(grep -v '"POST"' redirect.log)
stop "$pid"; stop "$rpid"

receive hostile hostile.log; start_announce 127.0.0.1
check "a script as the answer is just a status" until_ok posted hostile.log 2
deny "and is never run" test -e /t/pwned
deny "or shown or kept" grep -rq pwned console fleet announce.err
stop "$pid"; stop "$rpid"

receive ok bad.log; start_announce '127.0.0.1/x;reboot'
check "a bad server name still shows the code" until_ok grep -qF "Code: $code" console
sleep 3
same "and sends nothing" "$(posts bad.log)" 0
stop "$pid"; stop "$rpid"

U=/t/src/fleet/ctk-announce.service
check "it starts after the network and ssh" grep -qE '^After=.*network\.target.*ssh\.service' "$U"
deny "it does not wait for the network to be online" grep -qE '^[A-Za-z]+=.*network-online' "$U"
check "it never starts on an enrolled machine" grep -qxF 'ConditionPathExists=!/etc/ctk-fleet/enrolled' "$U"
check "it runs the program setup installs" grep -qxF 'ExecStart=/usr/local/sbin/ctk-announce' "$U"
check "it is started again after a fault, for ever" sh -c "grep -qxF Restart=on-failure $U && grep -qxF StartLimitIntervalSec=0 $U"
check "a server that never answers cannot hold it up" grep -qF -- '--connect-timeout 4 --max-time 5' "$announce"
check "it starts at boot" grep -qxF 'WantedBy=multi-user.target' "$U"

# --- the accounts ---------------------------------------------------------
# What the installer left behind: ci in sudo with a locked password; docker.
groupadd docker
useradd -m -s /bin/bash -G sudo ci && usermod -p '!' ci
setup() { PATH=/t/stubs:$PATH sh /t/a/first-boot/setup "$1"; }
rm -f systemctl.log
check "first-boot setup runs" setup http://127.0.0.1:8480
check "and can run again" setup http://127.0.0.1:8480
deny "a server URL with shell text is refused" setup 'http://a;reboot/'
same "ci is in docker and no longer in sudo" "$(id -nG ci)" "ci docker"
same "ctk-enrol has its own group only" "$(id -nG ctk-enrol)" ctk-enrol
same "agent has its own group only" "$(id -nG agent)" agent
check "ci lingers" test -e /var/lib/systemd/linger/ci
deny "ci has no login key" test -e /home/ci/.ssh/authorized_keys
check "ctk-enrol has sudo without a password" grep -qF 'NOPASSWD: ALL' <(sudo -n -l -U ctk-enrol)
check "agent has no sudo" grep -q 'not allowed' <(sudo -n -l -U agent)
check "ci has no sudo" grep -q 'not allowed' <(sudo -n -l -U ci)
check "sudoers parses" visudo -c
same "/etc/ctk-fleet" "$(stat -c '%U %a' /etc/ctk-fleet)" "root 755"
same "the box keeps the server's name" "$(cat /etc/ctk-fleet/announce-server)" 127.0.0.1
check "the announcer is installed" test -x /usr/local/sbin/ctk-announce
check "with its unit" cmp /etc/systemd/system/ctk-announce.service "$U"
check "and enabled" grep -q '^enable .*ctk-announce\.service' systemctl.log

mkdir -p /run/sshd && ssh-keygen -A >/dev/null
sshd -T > sshd.txt
for want in 'passwordauthentication no' 'kbdinteractiveauthentication no' 'permitrootlogin no' 'denyusers ci'; do
  check "sshd: $want" grep -qx "$want" sshd.txt
done
/usr/sbin/sshd -p 2222 -o ListenAddress=127.0.0.1 -o PidFile=/t/sshd.pid
until_ok test -s /t/sshd.pid
echo "[127.0.0.1]:2222 $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" > /t/hostkeys
as() {  # key user command...
  local key=$1 user=$2; shift 2
  ssh -p 2222 -i "/t/$key" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile=/t/hostkeys -o LogLevel=ERROR "$user@127.0.0.1" "$@"
}
check "the enrolment key opens ctk-enrol, with sudo" as enrol ctk-enrol sudo -n true
check "the agents' key opens agent" as agent agent true
deny "and agent cannot sudo" as agent agent sudo -n true
same "login keys are root's" "$(stat -c '%U %a' /etc/ssh/ctk-keys/agent)" "root 644"
as agent agent 'mkdir -p ~/.ssh; cat > ~/.ssh/authorized_keys' < enrol.pub
deny "a key an agent adds in its home opens nothing" as enrol agent true
deny "the agents' key does not open ctk-enrol" as agent ctk-enrol true
deny "the enrolment key does not open agent" as enrol agent true
deny "no key opens ci" as enrol ci true
deny "no key opens root" as enrol root true
install -d -m 700 -o ci -g ci /home/ci/.ssh
install -m 600 -o ci -g ci enrol.pub /home/ci/.ssh/authorized_keys
deny "ssh refuses ci even with a key added" as enrol ci true
kill "$(cat /t/sshd.pid)"

# --- the installer's last step --------------------------------------------
# The late_command as debian-installer gets it: continuation lines joined.
sed -n '/^d-i preseed\/late_command string/,$p' "$P" \
  | sed -e '1s/^d-i preseed\/late_command string *//' -e ':a' -e '/\\$/{N;s/\\\n//;ta' -e '}' \
  | sed -e 's|/target|/t/target|g' -e 's|/proc/cmdline|/t/cmdline|g' > late.sh
mkdir -p d-i
cat > d-i/in-target <<'EOF'
#!/bin/sh
echo "$*" >> /t/in-target.log
ls /t/target/root/first-boot >> /t/target.ls 2>/dev/null
exit 0
EOF
cat > d-i/wget <<'EOF'
#!/bin/sh
# wget -q -O DEST URL
[ -e /t/offline ] && exit 4
echo "$4" >> /t/wget.log
cp "/t/a/${4#http://10.9.8.7:8480/}" "$3"
EOF
cat > d-i/ip <<'EOF'
#!/bin/sh
echo "default via 10.9.8.1 dev lo "
EOF
chmod +x d-i/*
echo 'auto=true url=http://10.9.8.7:8480/preseed.cfg initrd=initrd.gz quiet' > cmdline
target() { rm -rf target wget.log in-target.log target.ls; mkdir -p target/etc target/root
  echo ci-runner > target/etc/hostname; printf '127.0.1.1\tci-runner\n' > target/etc/hosts; }
late() { PATH=/t/d-i:$PATH busybox sh -c "$(cat late.sh)"; }
target
check "the installer's last step runs" late
same "it fetches the first-boot files from the server it installed from" \
  "$(sed 's|^http://10.9.8.7:8480/first-boot/||' wget.log | LC_ALL=C sort | tr '\n' ' ')" \
  "agent.pub ctk-announce ctk-announce.service ctk-enrol.pub setup "
check "it runs setup in the new system with that server" \
  grep -qx 'sh /root/first-boot/setup http://10.9.8.7:8480' in-target.log
deny "and removes its copy" test -e target/root/first-boot
check "the hostname gets the network card's suffix" grep -qxE 'ci-runner-[0-9a-f]{4}' target/etc/hostname
target; touch offline
deny "a failed download fails the install" late

[ "$fails" -eq 0 ] && { echo "PASS (fleet)"; exit 0; }
echo "$fails failed (fleet)"; exit 1
