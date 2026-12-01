# vagrant (auto-generated from a session, pending Jon's review)

Personal collection of Vagrant setups. The active one is `pxe-multiboot/` (PXE server VM that installs headless Debian 13 on Minisforum MS-A2 CI runners); see `pxe-multiboot/CLAUDE.md` and `pxe-multiboot/README.md`.

- Default branch is `master`; work lands via PRs squash-merged (`gh pr merge --squash`). No CI checks are configured on the repo.
- Live hosts built from `pxe-multiboot/`: `ci1` and `ci2` (MS-A2, Debian 13, Wi-Fi), reachable with `ssh ci1` / `ssh ci2` (aliases in `~/.ssh/config`, key `~/.ssh/ci-runners`). Both run GitHub Actions org runners for `cybertoolchain` (labels `ctk-minisforum`, `ci1`/`ci2`) as boot services; registration is manual, not part of the PXE install.
- The PXE VM is halted when not provisioning. It serves an unauthenticated preseed and wipes the target disk, so only run it for a deliberate install.
