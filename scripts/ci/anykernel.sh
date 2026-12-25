### AnyKernel3 installer for POCO M5 / Redmi 11 Prime 4G (rock / MT6789)

properties() { '
kernel.string=__KERNEL_STRING__
do.devicecheck=1
do.modules=0
do.systemless=1
do.cleanup=1
do.cleanuponabort=0
device.name1=rock
device.name2=stone
device.name3=POCO M5
device.name4=
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; }

BLOCK=boot;
IS_SLOT_DEVICE=auto;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

. tools/ak3-core.sh;

split_boot;
ui_print " ";
ui_print "  Linux __KERNEL_VERSION__ | SukiSU + KPM + SUSFS (Kleaf)";
ui_print " ";
flash_boot;
