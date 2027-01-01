PXE server for headless Debian 13 on Minisforum MS-A2 CI runners
=================================================================

`vagrant up` builds a small Debian 13 VM, bridged to your LAN, that PXE-boots
UEFI machines into an **unattended, headless Debian 13 (trixie)** install
(SSH key only, no desktop, passwordless sudo for the admin user), ready for a CI
runner host: Docker, buildx, jq, nftables and gh installed, the admin user in the
`docker` group and lingering (its user services start at boot).

Why Debian 13 for the MS-A2: kernel 6.12 supports its Ryzen 9 7945HX/9955HX,
Intel X710 (i40e), Intel i226-V (igc) and Realtek RTL8125 (r8169) in-tree, and
the install pulls `firmware-mediatek` (MT7922 Wi-Fi), `firmware-realtek` and
AMD microcode from `non-free-firmware`. Secure Boot works (signed shim/grub).

## Requirements on the Mac running Vagrant

- Vagrant 2.4+ with VirtualBox 7.1+, or VMware Fusion + `vagrant plugin install vagrant-vmware-desktop` (and the Vagrant VMware Utility).
- **A wired Ethernet connection** on the same LAN as the MS-A2s. PXE cannot run over Wi-Fi, and bridging a VM to a Mac's Wi-Fi is unreliable for DHCP/PXE. An Ethernet/Thunderbolt adapter is needed if the Mac has none.

## Use

```
export PXE_BRIDGE="en7: USB 10/100/1000 LAN"     # your wired adapter (VBoxManage list bridgedifs)
export PXE_SSH_KEY_FILE=~/.ssh/id_ed25519.pub     # default
export PXE_DISK=/dev/nvme0n1                      # DISK THAT GETS WIPED (default)
export PXE_WIFI_SSID=... PXE_WIFI_PSK=...         # optional, Wi-Fi on the installed hosts
vagrant up
```

Then, on each MS-A2: plug in a wired port, set UEFI boot order to network
(F7 / Del for setup), boot "Debian 13 headless (UEFI)". Install takes ~10
minutes; the host reboots into Debian. It installs on the port it booted from
(the boot loader passes that port's MAC), and takes its host name from the DHCP
reservation; with none, it is `ci-runner-<last 4 hex of the MAC>`. Wi-Fi comes up
on its own if configured (not for CI hosts: they are wired only).

`PXE_HOSTS="58:47:ca:aa:bb:01=ci3 58:47:ca:aa:bb:02=ci4"` gives each MAC its host
name when this VM is the DHCP server (`full` or `isolated` mode); in `proxy` mode
set the reservation on the router instead.

DHCP mode: `PXE_DHCP_MODE=proxy` (default) leaves your router's DHCP alone and
only adds PXE boot info. Use `full` only on an isolated network with no other DHCP server.

### Direct cable to one MS-A2 (no router) — the tested setup

```
export PXE_DHCP_MODE=isolated PXE_LOADER=ipxe PXE_ADMIN_USER=<you>
networksetup -setnetworkserviceenabled "USB 10/100/1000 LAN" off   # Mac must not take a lease from the VM
vagrant up
```

- `isolated`: the VM is the LAN's DHCP server, gateway and NAT (192.168.77.0/24); the host gets internet through the VM.
- `PXE_LOADER=ipxe` and **Secure Boot off** in the BIOS: on the MS-A2 firmware GRUB comes up with no network and no keyboard, iPXE works. (`grub` is the default and works where its network stack does.)
- After the install the host reboots; put NVMe first in the boot order (or it reinstalls), then reach it via the VM:
  `ssh -i ~/.ssh/ci-runners -o ProxyCommand="ssh -i .vagrant/machines/default/virtualbox/private_key -p 2250 -W %h:%p vagrant@127.0.0.1" <user>@<lease IP>`
  (lease IP: `/var/lib/misc/dnsmasq.leases` on the VM).
- Do one machine at a time; `vagrant halt` when finished.

### USB stick (when the firmware's own network boot fails)

With the VM running, format a stick as FAT32 and run
`./usb-stick.sh /Volumes/PXE <VM IP>` (on a Mac: `diskutil eraseDisk FAT32 PXE MBR /dev/diskN`
first, after checking N with `diskutil list`). It copies the VM's `ipxe.efi` to
`EFI/BOOT/BOOTX64.EFI` and an `autoexec.ipxe` that chains to the same `boot.ipxe`, so the
install is identical. It prints the loader's sha256 to compare with `sha256sum /srv/tftp/ipxe.efi`
on the VM (`USB_IPXE_SHA256=<hex>` makes the script refuse a mismatch). Boot the target from
USB with Secure Boot off. The stick holds no secret.

### BIOS checklist (Minisforum MS-A2, once per box; menu names vary by BIOS version)

1. Del at power-on for setup. Security: **Secure Boot off** (iPXE is unsigned).
2. Advanced > Network Stack: **enabled**, IPv4 PXE **enabled**, IPv6 PXE off.
3. Boot: network (or the USB stick) first for the install.
4. After the install: **NVMe first**, or the box reinstalls on the next boot.
5. Power: restore on AC power loss **on**, so a CI host comes back after an outage.
6. Note the wired MAC (Network Stack page or the label) for the DHCP reservation.

### CI runner hosts

The install stops at a clean host. The CI fleet's own onboarding command (in the CI
repo, run from the operator's laptop) does the rest: pinned checkout, secrets,
the runner installer, a burn-in run, a reboot proof and the shared labels. Never
hand-install `actions-runner` on these hosts.

## Fleet boot set (`PXE_FLEET=1`)

For a CI fleet where another server serves the boot files and enrols the machines.
It renders a folder of static files and does nothing else: no VM, no dnsmasq, no
nginx, nothing installed on the machine that renders. Without `PXE_FLEET=1`,
everything above works as before. The server that answers the boxes, and its "CI
machines page", are not in this repo: you bring your own.

```
PXE_FLEET=1 PXE_FLEET_OUT=~/fleet-set \
  PXE_ENROL_KEY="$(cat enrol.pub)" PXE_AGENT_KEY="$(cat agent.pub)" bash provision.sh
```

| Setting | Meaning | Default |
|---|---|---|
| `PXE_FLEET_OUT` | folder to render into; new or empty | required |
| `PXE_ENROL_KEY` | public key of the enrolment service (`ctk-enrol`) | required |
| `PXE_AGENT_KEY` | public key of the agents (`agent`), not the same key | required |
| `PXE_DISK` | disk that gets erased | `/dev/nvme0n1` |
| `PXE_HOSTNAME_PREFIX` | host name before the MAC suffix | `ci-runner` |
| `PXE_FLEET_CACHE` | downloads, about 500 MB | `~/.cache/pxe-fleet` |

It needs `curl`, `tar`, and `dpkg-deb`, or `ar` and `xz`. Serve the folder as it is at
`http://<server>:8480/`:

| Path | What it is |
|---|---|
| `/ipxe.efi` | Debian's iPXE (unsigned: Secure Boot off) |
| `/boot.ipxe` | asks for a key, then starts the installer |
| `/preseed.cfg` | the unattended install answers |
| `/d-i/linux`, `/d-i/initrd.gz`, `/d-i/firmware.cpio.gz` | Debian's network installer and firmware |
| `/first-boot/setup` | creates the accounts, installs the announcer |
| `/first-boot/ctk-enrol.pub`, `/first-boot/agent.pub` | the two public keys |
| `/first-boot/ctk-announce`, `/first-boot/ctk-announce.service` | code on the screen and announcement |

**No file holds an address.** `boot.ipxe` uses iPXE's `${cwduri}` (the folder it was
loaded from), the installer gets `url=` on the kernel command line, and the installed
box keeps the server name from that in `/etc/ctk-fleet/announce-server`.

**One digest approves the set.** The same inputs give the same bytes, and the render
ends with `boot_sha256`: the SHA-256 of the lines `<sha256>  <path>` sorted by path.
Debian's netboot, firmware and iPXE downloads are pinned in `fleet/inputs`. The pinned
installer kernel stops finding its modules when the mirror moves to a newer kernel:
refresh the pins, render again and approve the new digest.

**Booting a box.** Secure Boot off. Either have DHCP name
`http://<server>:8480/boot.ipxe` to iPXE, or make a stick with
`./usb-stick.sh /Volumes/PXE <server IPv4>:8480`. Then:

1. The screen says `Press I to ERASE /dev/nvme0n1 in this machine and install a CI
   machine`. A lowercase `i` installs. Any other key, or 60 seconds of nothing, erases
   nothing and boots the next device. Leave exactly one fixed disk in the machine: with
   more, or with none of that name, the install stops before it erases anything and the
   screen says so. A USB stick does not count; a USB hard disk or SSD does.
2. After the install the box reboots and shows its code on the main console:
   `Code: ABCD-EFGH-IJKL`, the start of the SHA-256 of its ssh host key in base32.
   Type it on the CI machines page. If no code shows, the last install step failed:
   install it again.
3. Every 15 seconds it POSTs a signed announcement to `http://<server>:8480/announce`
   until `/etc/ctk-fleet/enrolled` exists, then clears the message and disables itself.
   The answer is only a status code.

The announcement is `{"body": "<JSON text>", "sig": "<signature>"}`. `body` holds
`v`, `host_key`, `boot_id`, `threads`, `mem_gib`, `disk_gib`, `macs` and `address`;
`sig` is `ssh-keygen -Y sign -n ctk-ci-announce` over exactly those bytes with the
box's host key.

**Accounts.** `ci` runs the runners (docker group, lingering, no ssh login). `ctk-enrol`
has sudo without a password and only the enrolment key. `agent` has no docker and no
sudo, and only the agents' key. Password and root logins are off.

## Security notes

- This repo is public: it must never hold a password, a password hash, a Wi-Fi key or a
  private key. `./validate.sh --repo ..` checks the install configs, and `provision.sh`
  refuses to serve a preseed that fails `validate.sh`. `tests/run.sh` runs both, plus a
  full render in a Debian 13 container (needs Docker).
- Only a public key goes on the hosts; `provision.sh` refuses anything else in `PXE_SSH_KEY`.
  Password and root logins over ssh are off.
- The preseed (contains your public key and, if set, the Wi-Fi PSK via `/wifi.sh`) is served over plain HTTP to anyone on the LAN while the VM runs. Run `vagrant halt` when done, and use a throwaway Wi-Fi password or add Wi-Fi by hand after install.
- The install **erases `PXE_DISK` on every machine that boots the menu entry**, with a 5 second delay and no confirmation. Halt the server when not provisioning.
- The admin user has no password at install; SSH is key-only. Set one afterwards (`sudo passwd <user>`) if you want console logins.
- The fleet set holds two public keys and no secret. A box fetches it over plain HTTP and
  does not check what it got: `boot_sha256` tells the server what it serves, not the box
  what it received. Install only on a network where nobody can answer as the server.
  Debian's packages are still checked by apt.
- On a fleet box `ci` is in the `docker` group, which is as good as root there: a CI job
  that breaks out of its container owns the box, its ssh host key included.

## Layout

- `Vagrantfile`: VM, providers, settings via `PXE_*` env vars
- `provision.sh`: installs dnsmasq (TFTP + proxyDHCP) and nginx, downloads the Debian netboot image and firmware bundle, renders the preseed
- `preseed.cfg.tpl`: the unattended install answers
- `validate.sh`: refuses passwords, hashes, Wi-Fi keys and private keys
- `usb-stick.sh`: USB boot stick for a machine whose network boot fails
- `fleet-render.sh`, `fleet/`: the fleet boot set (`PXE_FLEET=1`); `fleet/inputs` pins
  the downloads
- `tests/run.sh`: the checks above plus a render in Debian 13 (Docker). `tests/run.sh fleet`
  runs only the fleet checks (`tests/fleet.sh`, with `tests/receiver.py` as the server)
- `tests/install-vm.sh`: a real unattended install into a throwaway UEFI VM with a blank
  2 TB disk, on a Linux host with Docker and `/dev/kvm`; checks every volume. `--twice`
  also reinstalls over the first install. About 10 minutes a round; run it after any
  change to the disk recipe or the package list. `--fleet` boots the fleet set through
  iPXE: the key prompt, the install, the code on the console, the announcement and the
  three accounts.

## Disk layout

One EFI partition, then one LVM volume group (`vg0`). Each kind of writer gets its own
volume, so a runaway CI job fills Docker's volume and nothing else. On a 2 TB drive:

| Volume | Mounted at | Size | Holds |
|---|---|---|---|
| root | `/` | 80 GiB | the OS and its logs |
| swap | | 32 GiB | |
| home | `/home` | 200 GiB | the admin user, runner checkouts |
| docker | `/var/lib/docker` | 350 GiB | job containers, images, caches |
| rancher | `/var/lib/rancher` | 60 GiB | the cluster and its database |
| images | `/var/lib/cluster-images` | 120 GiB | a container image mirror |

About half of the drive (1 TB) stays unallocated: for a CI virtual machine's disk (about
400 GiB), job checkpoints, databases, and at least 10% never used, to keep the SSD fast.
Sizes start small on purpose: growing is one command, shrinking means unmounting. Grow a volume while it is in use: `sudo lvextend -r -L +50G vg0/docker`.
Smaller drives get the same volumes, scaled down. The free share comes from
`guided_size` in `preseed.cfg.tpl`: the installer always gives its last volume
everything that is left of that, whatever maximum the recipe names.

The older Ubuntu 14.04 / BIOS multi-ISO version of this repo is in git history.
