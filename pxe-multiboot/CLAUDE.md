# pxe-multiboot (auto-generated from a session, pending Jon's review)

PXE server VM (Vagrant, box `bento/debian-13`, VirtualBox or vmware_desktop) that installs headless Debian 13 on UEFI machines (target: Minisforum MS-A2 CI runners).

- Settings are `PXE_*` env vars read by `Vagrantfile` (see README); no secrets in git.
- `provision.sh` renders `preseed.cfg.tpl` (`@@PLACEHOLDERS@@`) and configures dnsmasq (TFTP + proxyDHCP) and nginx. Test without a VM: run it in `docker run debian:trixie` with `SKIP_NETWORK_SERVICES=1 PXE_NIC=eth0 PRESEED_TPL=/src/preseed.cfg.tpl` (needs `iproute2`).
- UEFI boot chain (default `PXE_LOADER=grub`): dnsmasq -> `debian-installer/amd64/bootnetx64.efi` (signed shim) -> `grubx64.efi` -> our `grub/grub.cfg`; installer URL uses GRUB's `${net_default_server}`.
- On the MS-A2, GRUB gets no network or keyboard: use `PXE_LOADER=ipxe` (dnsmasq -> `ipxe.efi` -> `http://<vm>/boot.ipxe`) with Secure Boot OFF. `PXE_DHCP_MODE=isolated` = direct cable, VM is DHCP/NAT. Interface/hostname/username go on the kernel command line (preseed loads after networking); the NIC is the one that booted (`netcfg/choose_interface=${netX/mac}`; GRUB passes `BOOTIF`), the host name comes from DHCP (`PXE_HOSTS` in full/isolated mode).
- Network-first boot order reinstalls in a loop: put NVMe first after install, or turn `boot.ipxe` into `exit`.
- MS-A2 hardware: MT7922 Wi-Fi, X710 / i226-V / RTL8125 NICs; Debian 13 (kernel 6.12) + non-free-firmware. PXE needs wired; Wi-Fi is configured post-install via NetworkManager.
- Gotcha: the Mac has only Wi-Fi + Thunderbolt ports, so a wired adapter is needed to bridge the VM.
- Public repo: no password, hash, Wi-Fi key or private key ever (`validate.sh`). Run `tests/run.sh` before pushing.
- Disk layout is LVM (README "Disk layout"). The recipe's last volume takes all that is left of `partman-auto-lvm/guided_size`, whatever its maximum, so that percentage is what keeps space free. After any change to it run `tests/install-vm.sh --twice` on a Linux box with KVM: it installs for real, then reinstalls over the first.
