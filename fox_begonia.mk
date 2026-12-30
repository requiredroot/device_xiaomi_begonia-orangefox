#
# OrangeFox-specific settings for begonia.
# This file is included from BoardConfig.mk and inherited by twrp_begonia.mk,
# so plain TWRP/SHRP builds of this tree are unaffected by OrangeFox-only
# variables.
#

# Build metadata shown in recovery (About / build info).
OF_MAINTAINER := A X

# Official OrangeFox WLAN stack (fox_16.0_wifidev) with the full Wi-Fi UI.
OF_ENABLE_WLAN := 1

# Encryption / MIUI
OF_DONT_PATCH_ENCRYPTED_DEVICE := 1
OF_NO_MIUI_PATCH_WARNING := 1
OF_NO_TREBLE_COMPATIBILITY_CHECK := 1
OF_UNBIND_SDCARD_F2FS := 1
OF_PATCH_AVB20 := 1
# Allow TWRP to use the installed ROM's vendor fstab for /data and /metadata
# when it is available, because that fstab describes the crypto layout used
# by the installed ROM. The /data and /metadata lines in recovery.fstab are
# only a fallback. The build workflow applies scripts/patch_vold_dynamic_fbe.py
# to system/vold so vold reads /etc/additional.fstab and the actual /data/misc
# policy, supporting both FBE v1 and FBE v2 (metadata/wrapped-key aware).
#
# The vendor tree provides keymaster 4.0 (beanpod). This is only the fallback:
# OrangeFox still uses the installed ROM's version when it can detect one.
OF_DEFAULT_KEYMASTER_VERSION := 4.0
# This recovery only ships the keymaster 4.0 service, so do not let a
# ROM-provided 4.1/3.0 prop select a service that does not exist here.
TW_FORCE_KEYMASTER_VER := true
# Begonia ROMs often leave metadata unmounted until vold is ready.
OF_FBE_METADATA_MOUNT_IGNORE := 1
# TW_PREPARE_DATA_MEDIA_EARLY is already enabled in BoardConfig.mk.
OF_FIX_DECRYPTION_ON_DATA_MEDIA := 1

# Tools and backup behaviour
OF_ENABLE_LPTOOLS := 1
OF_ENABLE_ALL_PARTITION_TOOLS := 1
OF_USE_DMCTL := 1
OF_QUICK_BACKUP_LIST := /boot;/data;
OF_ENABLE_FRP_ADDON := 1
OF_FL_PATH1 := /sys/class/leds/torch-light2
OF_DISABLE_OTA_MENU := 1
OF_USE_LEGACY_BATTERY_SERVICES := 1
OF_USE_GREEN_LED := 0

# Display
OF_SCREEN_H := 2340
OF_STATUS_H := 80
OF_STATUS_INDENT_LEFT := 64
OF_STATUS_INDENT_RIGHT := 48
OF_HIDE_NOTCH := 1
OF_CLOCK_POS := 1
OF_OPTIONS_LIST_NUM := 12

# Keep log history only for non-stable builds.
ifeq ($(FOX_BUILD_TYPE),Stable)
  OF_DONT_KEEP_LOG_HISTORY := 1
endif

# Linux 7.4 begonia kernel has CONFIG_RD_LZMA=y (and CONFIG_RD_GZIP=y).
# OrangeFox maps this to BOARD_RAMDISK_USE_LZMA := true. LZMA keeps the
# recovery image within the 64 MiB partition budget alongside the 18 MiB
# 7.4 kernel payload; the prebuilt payload is checked by
# scripts/verify_prebuilt_kernel.py in CI.
OF_USE_LZMA_COMPRESSION := 1
OF_SPLASH_MAX_SIZE := 130

# Use magiskboot for boot/recovery patching.
OF_USE_MAGISKBOOT := 1
OF_USE_MAGISKBOOT_FOR_ALL_PATCHES := 1
