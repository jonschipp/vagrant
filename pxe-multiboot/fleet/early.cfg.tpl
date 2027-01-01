# Disk check (fleet): a machine with a second fixed disk is left alone. Linux may
# number two NVMe drives the other way round at the next boot, so the name on the
# key-press screen could be the wrong drive. It asks again for ever: a failed step
# would be skipped at the next Enter. The installer's own message box is used, since
# text written to its console does not show.
d-i partman/early_command string \
  n=0 ; \
  for s in /sys/block/*; do \
    [ -e "$s/device" ] && [ "$(cat "$s/removable")" = 0 ] && [ "$(cat "$s/size")" != 0 ] && [ "$(cat "$s/hidden" 2>/dev/null)" != 1 ] && n=$((n+1)) ; \
  done ; \
  while [ "$n" != 1 ] || [ ! -b "@@DISK@@" ]; do \
    { echo "Template: ctk/one-disk" ; echo "Type: error" ; echo "Description: Nothing was erased" ; \
      echo " This machine must have exactly one fixed disk, @@DISK@@. It has $n." ; \
      echo " ." ; echo " Turn it off, leave one disk in, and start it again." ; } > /tmp/one-disk.templates ; \
    debconf-loadtemplate ctk /tmp/one-disk.templates ; \
    sh -c ". /usr/share/debconf/confmodule ; db_fset ctk/one-disk seen false ; db_input critical ctk/one-disk ; db_go" ; \
    sleep 2 ; \
  done ; \
  debconf-set partman-auto/disk "@@DISK@@"
