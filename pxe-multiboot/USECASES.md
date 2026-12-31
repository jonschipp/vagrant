# Use cases

- [x] As an operator, I can PXE boot a UEFI machine and get an unattended headless Debian 13 install with my SSH key (verified on a real MS-A2 over a direct cable via iPXE: key login and sudo work; Wi-Fi chip and driver present).
- [x] As an operator, I can PXE install two Minisforum MS-A2 hosts and have them come up on Wi-Fi as CI runners (verified live 2026-11-30: ci1 and ci2 installed, on Wi-Fi, reachable by `ssh ci1`/`ssh ci2`, GitHub runners online in cybertoolchain, ci2 runner returned on its own after a reboot).
- [x] As an operator, I can run the PXE server VM on the Mac with VirtualBox (validated; VMware Fusion not tested).
- [ ] As an operator, each installed host registers itself as a CI runner (not built; runner software is out of scope so far).
- [ ] As an operator, I can PXE install a new CI host that comes up wired on the port it booted from, named by its DHCP reservation, with Docker, buildx, jq, nftables and gh, the admin user in the docker group and lingering, ready for the fleet's onboarding command the same day (built and render-tested 2026-12-01; not yet installed on a real box).
- [ ] As an operator, I can boot the same install from a USB stick when a machine's network boot fails (built and tested against a local server 2026-12-01; not yet booted on hardware).
- [ ] As the owner of a public repo, I can be sure no password, hash, Wi-Fi key or private key is committed or served (validate.sh on the repo and on every rendered preseed; tests/run.sh passes 2026-12-01; open until merged and used for a real install).
- [ ] As an operator, I can install a host whose CI jobs, cluster database and OS each have their own disk volume, with room left to grow any of them (proven in a VM by tests/install-vm.sh; not yet installed on hardware).
- [ ] As an operator, I can render the whole boot set of a CI fleet as static files that hold no address or secret, and approve it by one SHA-256 (render and container tests; not yet served to a real machine).
- [ ] As someone at a new machine, nothing is erased unless I press a key; left alone it boots what it booted before (script checked; not yet seen in a VM install or on hardware).
- [ ] As the owner of a fleet, a freshly installed box shows a code on its screen and announces itself with a signature only it can make, so I can match the machine in front of me to the request (the announcer is tested in a Debian 13 container; tests/install-vm.sh --fleet not yet run; not yet on hardware).
- [ ] As the owner of a fleet, a new box has separate accounts for running CI, for setting it up and for agents that may only look (setup tested in a container; not yet in a real install).
