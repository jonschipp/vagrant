### Debian 13 (trixie) unattended install: headless server, UEFI, wired install.
### Rendered by provision.sh; @@PLACEHOLDERS@@ are filled in at provision time.

d-i debian-installer/locale string en_US.UTF-8
d-i keyboard-configuration/xkb-keymap select us

# Network: the boot loader passes the MAC that booted (iPXE netcfg/choose_interface,
# GRUB BOOTIF), so the install uses that wired port; `auto` is only the fallback.
# The host name comes from the DHCP reservation; get_hostname is only the default
# when DHCP sends none (netcfg/hostname would override DHCP, so it is not set).
d-i netcfg/choose_interface select auto
d-i netcfg/get_hostname string @@HOSTNAME_PREFIX@@
d-i netcfg/get_domain string
d-i hw-detect/load_firmware boolean true

# Mirror
d-i mirror/country string manual
d-i mirror/protocol string http
d-i mirror/http/hostname string deb.debian.org
d-i mirror/http/directory string /debian
d-i mirror/http/proxy string

# Accounts: no root login, key-only admin user with passwordless sudo
d-i passwd/root-login boolean false
d-i passwd/make-user boolean true
d-i passwd/user-fullname string Administrator
d-i passwd/username string @@ADMIN_USER@@
d-i passwd/user-password-crypted password !

# Clock
d-i clock-setup/utc boolean true
d-i time/zone string America/New_York
d-i clock-setup/ntp boolean true

# Disk: WIPES @@DISK@@ and uses the whole disk (UEFI/GPT): an EFI partition, and one
# LVM volume group (vg0) for everything else. One volume per kind of writer, so a
# runaway CI job fills only Docker's volume and cannot stop the OS or the cluster's
# database. Sizes are "min priority max" in MB. The installer hands out only
# guided_size of the group (its last volume takes all that is left of that, whatever
# its max says); the rest stays free for later volumes (grow one: lvextend -r).
d-i partman/early_command string debconf-set partman-auto/disk "@@DISK@@"
d-i partman-auto/disk string @@DISK@@
d-i partman-auto/method string lvm
d-i partman-auto-lvm/new_vg_name string vg0
d-i partman-auto-lvm/guided_size string 46%
d-i partman-auto-lvm/no_boot boolean true
d-i partman-lvm/device_remove_lvm boolean true
d-i partman-lvm/confirm boolean true
d-i partman-lvm/confirm_nooverwrite boolean true
d-i partman-auto/choose_recipe select ci-host
d-i partman-auto/expert_recipe string ci-host :: \
  1024 1024 1024 free $iflabel{ gpt } $reusemethod{ } method{ efi } format{ } . \
  100000 1000000 -1 ext4 method{ lvm } vg_name{ vg0 } . \
  20000 30000 86000 ext4 $lvmok{ } in_vg{ vg0 } lv_name{ root } method{ format } format{ } use_filesystem{ } filesystem{ ext4 } mountpoint{ / } . \
  4000 8000 34000 linux-swap $lvmok{ } in_vg{ vg0 } lv_name{ swap } method{ swap } format{ } . \
  10000 60000 215000 ext4 $lvmok{ } in_vg{ vg0 } lv_name{ home } method{ format } format{ } use_filesystem{ } filesystem{ ext4 } mountpoint{ /home } . \
  30000 100000 376000 ext4 $lvmok{ } in_vg{ vg0 } lv_name{ docker } method{ format } format{ } use_filesystem{ } filesystem{ ext4 } mountpoint{ /var/lib/docker } . \
  10000 20000 64000 ext4 $lvmok{ } in_vg{ vg0 } lv_name{ rancher } method{ format } format{ } use_filesystem{ } filesystem{ ext4 } mountpoint{ /var/lib/rancher } . \
  20000 30000 129000 ext4 $lvmok{ } in_vg{ vg0 } lv_name{ images } method{ format } format{ } use_filesystem{ } filesystem{ ext4 } mountpoint{ /var/lib/cluster-images } .
d-i partman-efi/non_efi_system boolean true
d-i partman-partitioning/confirm_write_new_label boolean true
d-i partman/choose_partition select finish
d-i partman/confirm boolean true
d-i partman/confirm_nooverwrite boolean true
d-i partman-basicfilesystems/no_swap boolean false

# Packages: standard system + ssh, NO desktop. Non-free firmware for the
# MS-A2's MediaTek MT7922 Wi-Fi and Realtek RTL8125 NIC. Docker (Debian's), buildx,
# jq, nftables and gh are what a CI runner host needs before its own installer runs.
tasksel tasksel/first multiselect standard, ssh-server
d-i pkgsel/include string sudo curl git ca-certificates wpasupplicant network-manager firmware-mediatek firmware-realtek firmware-amd-graphics amd64-microcode docker.io docker-buildx jq nftables gh lvm2
d-i pkgsel/upgrade select full-upgrade
d-i pkgsel/update-policy select unattended-upgrades
popularity-contest popularity-contest/participate boolean false
d-i apt-setup/non-free-firmware boolean true
d-i apt-setup/non-free boolean false
d-i apt-setup/contrib boolean false

# Bootloader (UEFI)
d-i grub-installer/only_debian boolean true
d-i grub-installer/with_other_os boolean false
d-i grub-installer/force-efi-extra-removable boolean true

d-i finish-install/reboot_in_progress note

# Post-install: ssh by key only (and never as root), sudo, docker group,
# linger (the user's services start at boot), host name fallback, optional Wi-Fi.
d-i preseed/late_command string \
  in-target mkdir -p -m 700 /home/@@ADMIN_USER@@/.ssh ; \
  echo '@@SSH_KEY@@' > /target/home/@@ADMIN_USER@@/.ssh/authorized_keys ; \
  in-target chown -R @@ADMIN_USER@@:@@ADMIN_USER@@ /home/@@ADMIN_USER@@/.ssh ; \
  in-target chmod 600 /home/@@ADMIN_USER@@/.ssh/authorized_keys ; \
  echo '@@ADMIN_USER@@ ALL=(ALL) NOPASSWD:ALL' > /target/etc/sudoers.d/90-@@ADMIN_USER@@ ; \
  chmod 440 /target/etc/sudoers.d/90-@@ADMIN_USER@@ ; \
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' > /target/etc/ssh/sshd_config.d/10-key-only.conf ; \
  in-target usermod -aG docker @@ADMIN_USER@@ ; \
  in-target systemctl enable fstrim.timer ; \
  mkdir -p /target/var/lib/systemd/linger ; touch /target/var/lib/systemd/linger/@@ADMIN_USER@@ ; \
  if [ "$(cat /target/etc/hostname)" = "@@HOSTNAME_PREFIX@@" ]; then \
    mac=$(cat /sys/class/net/$(ip -o route show default | sed 's/.* dev \([^ ]*\).*/\1/' | head -n1)/address | tr -d : | tail -c 5) ; \
    echo "@@HOSTNAME_PREFIX@@-$mac" > /target/etc/hostname ; \
    sed -i "s/^127\.0\.1\.1.*/127.0.1.1 @@HOSTNAME_PREFIX@@-$mac/" /target/etc/hosts ; \
  fi ; \
  wget -q -O /tmp/wifi.sh http://@@PXE_IP@@/wifi.sh && sh /tmp/wifi.sh /target || true
