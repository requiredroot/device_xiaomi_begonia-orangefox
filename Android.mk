#
# Copyright (C) 2022 The Android Open Source Project
# Copyright (C) 2022 SebaUbuntu's TWRP device tree generator
#
# SPDX-License-Identifier: Apache-2.0
#

LOCAL_PATH := $(call my-dir)

ifeq ($(TARGET_DEVICE),begonia)
include $(call all-subdir-makefiles,$(LOCAL_PATH))

# Runs after bootable/recovery/orangefox.mk so our wrappers replace the
# upstream dhcptool -> dhcpdbg symlink and the wpa_cli binary, prune helper
# scripts that are no longer needed under their source names, and set
# explicit modes on every ramdisk WLAN file (including the BusyBox binary
# supplied via FOX_USE_BUSYBOX_BINARY).
BOARD_RECOVERY_IMAGE_PREPARE += \
    rm -f "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/dhcptool" && \
    cp -fp "$(DEVICE_PATH)/recovery/root/system/bin/begonia-dhcptool.sh" "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/dhcptool" && \
    rm -f "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/begonia-dhcptool.sh" && \
    chmod 0755 "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/dhcptool";
BOARD_RECOVERY_IMAGE_PREPARE += \
    cp -fp "$(TARGET_OUT_VENDOR_EXECUTABLES)/wpa_cli" "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wpa_cli.real" && \
    cp -fp "$(DEVICE_PATH)/recovery/root/system/bin/begonia-wpa-cli.sh" "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wpa_cli" && \
    rm -f "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/begonia-wpa-cli.sh" && \
    chmod 0755 "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wpa_cli" "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wpa_cli.real";
BOARD_RECOVERY_IMAGE_PREPARE += \
    chmod 0755 \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wifi-start.sh" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wifi-env.sh" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wifi-ns.sh" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wmt_loader" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wmt_launcher" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wlan_assistant" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wpa_supplicant" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wpa_cli" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/wpa_cli.real" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/dhcptool" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/bin/dhcpdbg";
BOARD_RECOVERY_IMAGE_PREPARE += \
    if [ -f "$(TARGET_RECOVERY_ROOT_OUT)/sbin/busybox" ]; then \
        chmod 0755 "$(TARGET_RECOVERY_ROOT_OUT)/sbin/busybox"; \
    fi;
BOARD_RECOVERY_IMAGE_PREPARE += \
    chmod 0755 \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/etc/firmware" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/etc/wifi" \
        "$(TARGET_RECOVERY_ROOT_OUT)/vendor/etc/wifi" && \
    chmod 0644 \
        "$(TARGET_RECOVERY_ROOT_OUT)/init.recovery.wifi.rc" \
        "$(TARGET_RECOVERY_ROOT_OUT)/system/etc/wifi/wpa_supplicant.conf" \
        "$(TARGET_RECOVERY_ROOT_OUT)/vendor/etc/wifi/wpa_supplicant.conf" \
        "$(TARGET_RECOVERY_ROOT_OUT)"/system/etc/firmware/*;
endif
