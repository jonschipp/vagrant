# Disk check (fleet): a machine with a second fixed disk is left alone. Linux may
# number two NVMe drives the other way round at the next boot, so the name on the
# key-press screen could be the wrong drive. It waits here for ever: a failed step
# would be skipped at the next Enter.
d-i partman/early_command string \
  n=0 ; \
  for s in /sys/block/*; do \
    [ -e "$s/device" ] && [ "$(cat "$s/removable")" = 0 ] && [ "$(cat "$s/size")" != 0 ] && [ "$(cat "$s/hidden" 2>/dev/null)" != 1 ] && n=$((n+1)) ; \
  done ; \
  while [ "$n" != 1 ] || [ ! -b "@@DISK@@" ]; do \
    printf '\n\n  NOTHING WAS ERASED. This machine must have exactly one fixed disk, @@DISK@@.\n  It has %s. Turn it off, leave one disk in, and start again.\n' "$n" > /dev/tty1 ; \
    sleep 10 ; \
  done ; \
  debconf-set partman-auto/disk "@@DISK@@"
