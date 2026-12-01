# Use cases

- [x] As an operator, I can PXE boot a UEFI machine and get an unattended headless Debian 13 install with my SSH key (verified on a real MS-A2 over a direct cable via iPXE: key login and sudo work; Wi-Fi chip and driver present).
- [ ] As an operator, I can PXE install two Minisforum MS-A2 hosts and have them come up on Wi-Fi as CI runners (needs a real boot test).
- [x] As an operator, I can run the PXE server VM on the Mac with VirtualBox (validated; VMware Fusion not tested).
- [ ] As an operator, each installed host registers itself as a CI runner (not built; runner software is out of scope so far).
