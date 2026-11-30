# pxe-multiboot (auto-generated from a session, pending Jon's review)

PXE server VM (Vagrant, box `bento/debian-13`, VirtualBox or vmware_desktop) that installs headless Debian 13 on UEFI machines (target: Minisforum MS-A2 CI runners).

- Settings are `PXE_*` env vars read by `Vagrantfile` (see README); no secrets in git.
- `provision.sh` renders `preseed.cfg.tpl` (`@@PLACEHOLDERS@@`) and configures dnsmasq (TFTP + proxyDHCP) and nginx. Test without a VM: run it in `docker run debian:trixie` with `SKIP_NETWORK_SERVICES=1 PXE_NIC=eth0 PRESEED_TPL=/src/preseed.cfg.tpl` (needs `iproute2`).
- UEFI boot chain: dnsmasq -> `debian-installer/amd64/bootnetx64.efi` (signed shim) -> `grubx64.efi` -> our `grub/grub.cfg`; installer URL uses GRUB's `${net_default_server}`.
- MS-A2 hardware: MT7922 Wi-Fi, X710 / i226-V / RTL8125 NICs; Debian 13 (kernel 6.12) + non-free-firmware. PXE needs wired; Wi-Fi is configured post-install via NetworkManager.
- Gotcha: the Mac has only Wi-Fi + Thunderbolt ports, so a wired adapter is needed to bridge the VM.
