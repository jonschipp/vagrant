# Post-install (fleet): fetch the first-boot files from the server this machine
# installed from (the kernel line's url=, so no address is written here) and run
# setup in the new system. A failure shows an error; after Enter the installer goes on, and
# the box starts with no code on its screen: install it again.
d-i preseed/late_command string \
  set -e ; \
  for a in $(cat /proc/cmdline); do case $a in url=*) u=${a#url=} ;; esac ; done ; \
  b=${u%/*} ; \
  mkdir -p /target/root/first-boot ; \
  for f in setup ctk-enrol.pub agent.pub ctk-announce ctk-announce.service; do \
    wget -q -O /target/root/first-boot/$f "$b/first-boot/$f" ; \
  done ; \
  in-target sh /root/first-boot/setup "$b" ; \
  rm -rf /target/root/first-boot ; \
  if [ "$(cat /target/etc/hostname)" = "@@HOSTNAME_PREFIX@@" ]; then \
    mac=$(cat /sys/class/net/$(ip -o route show default | sed 's/.* dev \([^ ]*\).*/\1/' | head -n1)/address | tr -d : | tail -c 5) ; \
    echo "@@HOSTNAME_PREFIX@@-$mac" > /target/etc/hostname ; \
    sed -i "s/^127\.0\.1\.1.*/127.0.1.1 @@HOSTNAME_PREFIX@@-$mac/" /target/etc/hosts ; \
  fi
