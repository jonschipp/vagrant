#!ipxe
# No address here: ${cwduri} is the folder this script was loaded from.
# The key is a lowercase i; anything else, or 60 s of nothing, erases nothing.
prompt --key i --timeout 60000 Press I to ERASE @@DISK@@ in this machine and install a CI machine || goto next_device
kernel ${cwduri}d-i/linux auto=true priority=critical netcfg/choose_interface=${netX/mac} netcfg/get_hostname=@@HOSTNAME_PREFIX@@ netcfg/get_domain=local passwd/username=ci url=${cwduri}preseed.cfg initrd=initrd.gz initrd=firmware.cpio.gz --- quiet
initrd --name initrd.gz ${cwduri}d-i/initrd.gz
initrd --name firmware.cpio.gz ${cwduri}d-i/firmware.cpio.gz
boot
:next_device
exit 1
