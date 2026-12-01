### Debian 13 (trixie) unattended install: headless server, UEFI, wired install.
### Rendered by provision.sh; @@PLACEHOLDERS@@ are filled in at provision time.

d-i debian-installer/locale string en_US.UTF-8
d-i keyboard-configuration/xkb-keymap select us

# Network: use the wired link, never prompt. Wi-Fi is configured post-install.
d-i netcfg/choose_interface select auto
d-i netcfg/get_hostname string @@HOSTNAME_PREFIX@@
d-i netcfg/get_domain string
d-i netcfg/hostname string @@HOSTNAME_PREFIX@@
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

# Disk: WIPES @@DISK@@ and uses the whole disk (UEFI/GPT, single root + EFI)
d-i partman/early_command string debconf-set partman-auto/disk "@@DISK@@"
d-i partman-auto/disk string @@DISK@@
d-i partman-auto/method string regular
d-i partman-auto/choose_recipe select atomic
d-i partman-efi/non_efi_system boolean true
d-i partman-partitioning/confirm_write_new_label boolean true
d-i partman/choose_partition select finish
d-i partman/confirm boolean true
d-i partman/confirm_nooverwrite boolean true
d-i partman-basicfilesystems/no_swap boolean false

# Packages: standard system + ssh, NO desktop. Non-free firmware for the
# MS-A2's MediaTek MT7922 Wi-Fi and Realtek RTL8125 NIC.
tasksel tasksel/first multiselect standard, ssh-server
d-i pkgsel/include string sudo curl git ca-certificates wpasupplicant network-manager firmware-mediatek firmware-realtek firmware-amd-graphics amd64-microcode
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

# Post-install: ssh key, sudo, unique hostname, optional Wi-Fi
d-i preseed/late_command string \
  in-target mkdir -p -m 700 /home/@@ADMIN_USER@@/.ssh ; \
  echo '@@SSH_KEY@@' > /target/home/@@ADMIN_USER@@/.ssh/authorized_keys ; \
  in-target chown -R @@ADMIN_USER@@:@@ADMIN_USER@@ /home/@@ADMIN_USER@@/.ssh ; \
  in-target chmod 600 /home/@@ADMIN_USER@@/.ssh/authorized_keys ; \
  echo '@@ADMIN_USER@@ ALL=(ALL) NOPASSWD:ALL' > /target/etc/sudoers.d/90-@@ADMIN_USER@@ ; \
  chmod 440 /target/etc/sudoers.d/90-@@ADMIN_USER@@ ; \
  mac=$(cat /sys/class/net/$(ip -o route show default | sed 's/.* dev \([^ ]*\).*/\1/' | head -n1)/address | tr -d : | tail -c 5) ; \
  echo "@@HOSTNAME_PREFIX@@-$mac" > /target/etc/hostname ; \
  sed -i "s/^127\.0\.1\.1.*/127.0.1.1 @@HOSTNAME_PREFIX@@-$mac/" /target/etc/hosts ; \
  wget -q -O /tmp/wifi.sh http://@@PXE_IP@@/wifi.sh && sh /tmp/wifi.sh /target || true
