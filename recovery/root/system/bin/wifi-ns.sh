#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Shared Wi-Fi bring-up helpers for the recovery services.  This file is
# source-only: sourcing it defines constants and functions and performs no
# action by itself.

WIFI_IFACE=wlan0
WIFI_CTRL_DIR=/tmp/recovery/sockets
WIFI_CONF=/system/etc/wifi/wpa_supplicant.conf
WIFI_READY_MARKER=/tmp/recovery/.wmt-ready
WIFI_LOADED_MARKER=/tmp/recovery/.wmt-loaded
WIFI_LOADER_LOG=/tmp/recovery/wmt-loader.log
WIFI_FW_DIR=/vendor/firmware

# Every helper used by the Wi-Fi scripts must exist in the ramdisk.  This is
# checked before the first mount/awk call so a broken/minimal ramdisk fails
# cleanly instead of half-configuring the namespace.
wifi_verify_tools() {
    _wifi_missing=""

    for _wifi_f in \
        /system/bin/sh \
        /system/bin/awk \
        /system/bin/mount \
        /system/bin/umount \
        /system/bin/mkdir \
        /system/bin/chmod \
        /system/bin/chown \
        /system/bin/chgrp \
        /system/bin/mv \
        /system/bin/cat \
        /system/bin/grep \
        /system/bin/logcat \
        /system/bin/timeout \
        /system/bin/pidof \
        /system/bin/sleep \
        /system/bin/getprop \
        /system/bin/setprop \
        /system/bin/ifconfig \
        /system/bin/printf \
        /system/bin/touch \
        /system/bin/rm \
        /system/bin/ls \
        /system/bin/ps \
        /system/bin/dmesg \
        /system/bin/tail
    do
        [ -x "${_wifi_f}" ] || _wifi_missing="${_wifi_missing} ${_wifi_f}"
    done

    [ -x /sbin/busybox ] || _wifi_missing="${_wifi_missing} /sbin/busybox"

    if [ -n "${_wifi_missing}" ]; then
        echo "wifi-ns: missing required recovery tools:${_wifi_missing}" >&2
        return 1
    fi
    return 0
}

# Give a socket directory to wifi:wifi (uid/gid 1010).  AOSP 16 wpa_supplicant
# drops to uid 1010 with only CAP_NET_ADMIN|CAP_NET_RAW and lchown()s its
# control directory/socket; that fails with EPERM unless the directory is
# already owned by uid 1010.  Numeric ownership is preferred; if toybox cannot
# parse it, try the generated android_ids name and finally chgrp as a last
# resort.  Every failure is fatal so we never start wpa_supplicant against an
# unusable socket dir.
wifi_chown_wifi_dir() {
    _wifi_dir="$1"
    if /system/bin/chown 1010:1010 "${_wifi_dir}" >/dev/null 2>&1; then
        return 0
    fi
    if /system/bin/chown wifi:wifi "${_wifi_dir}" >/dev/null 2>&1; then
        return 0
    fi
    if /system/bin/chown 1010:0 "${_wifi_dir}" >/dev/null 2>&1 && \
       /system/bin/chgrp wifi "${_wifi_dir}" >/dev/null 2>&1; then
        return 0
    fi
    echo "wifi-ns: failed to set wifi:wifi ownership on ${_wifi_dir}" >&2
    return 1
}

# Fail unless every mount in our mount namespace is private (no shared or
# slave propagation left).  A private tree keeps our detach operations and
# private /data tmpfs from ever reaching recovery's main mount namespace.
wifi_verify_private_mounts() {
    /system/bin/awk '
        BEGIN { bad = 0; lines = 0 }
        {
            lines++
            sep = 0
            for (i = 7; i <= NF; i++) {
                if ($i == "-") {
                    sep = 1
                    break
                }
                if ($i ~ /^(shared|master):/)
                    bad = 1
            }
            if (!sep)
                bad = 1
        }
        END {
            if (lines == 0)
                bad = 1
            exit bad
        }
    ' /proc/self/mountinfo
}

wifi_make_root_private() {
    if /sbin/busybox mount --make-rprivate / >/dev/null 2>&1; then
        :
    else
        # Toybox maps rprivate to MS_SLAVE|MS_REC, so this is only a fallback;
        # the mountinfo check below is authoritative either way.
        /system/bin/mount -o rprivate none / >/dev/null 2>&1 || true
    fi

    if ! wifi_verify_private_mounts; then
        echo "wifi-ns: mount propagation is not private; refusing to continue" >&2
        return 1
    fi
    return 0
}

wifi_list_partition_mounts() {
    /system/bin/awk '
        BEGIN {
            n = split("/vendor /vendor_dlkm /system /system_ext /product /odm /odm_dlkm", roots, " ")
        }
        function under(path, root) {
            return path == root || index(path, root "/") == 1
        }
        {
            path = $5
            for (i = 1; i <= n; i++) {
                if (under(path, roots[i])) {
                    mounts[++count] = path
                    break
                }
            }
        }
        END {
            # Deepest paths first so child mounts go before their parents.
            for (i = 1; i <= count; i++) {
                for (j = i + 1; j <= count; j++) {
                    if (length(mounts[j]) > length(mounts[i])) {
                        tmp = mounts[i]
                        mounts[i] = mounts[j]
                        mounts[j] = tmp
                    }
                }
            }
            for (i = 1; i <= count; i++)
                print mounts[i]
        }
    ' /proc/self/mountinfo
}

wifi_has_partition_mounts() {
    /system/bin/awk '
        BEGIN {
            n = split("/vendor /vendor_dlkm /system /system_ext /product /odm /odm_dlkm", roots, " ")
            found = 0
        }
        function under(path, root) {
            return path == root || index(path, root "/") == 1
        }
        {
            path = $5
            for (i = 1; i <= n; i++) {
                if (under(path, roots[i])) {
                    found = 1
                    exit
                }
            }
        }
        END {
            exit !found
        }
    ' /proc/self/mountinfo
}

wifi_detach_partition_mounts() {
    _wifi_mnts="$(wifi_list_partition_mounts)" || return 1

    if [ -n "${_wifi_mnts}" ]; then
        while IFS= read -r _wifi_mp; do
            [ -n "${_wifi_mp}" ] || continue
            if /system/bin/umount -l "${_wifi_mp}" >/dev/null 2>&1; then
                :
            elif [ -x /sbin/busybox ] && /sbin/busybox umount -l "${_wifi_mp}" >/dev/null 2>&1; then
                :
            else
                echo "wifi-ns: failed to detach mount ${_wifi_mp}" >&2
                return 1
            fi
        done <<EOF
${_wifi_mnts}
EOF
    fi

    if wifi_has_partition_mounts; then
        echo "wifi-ns: ROM system/vendor mounts remain visible; refusing to continue" >&2
        return 1
    fi
    return 0
}

# The Wi-Fi stack must come entirely from the ramdisk.  Once the system and
# vendor mounts are detached, make sure every essential file is really there
# before any driver or supplicant process is started.
wifi_verify_ramdisk_files() {
    _wifi_missing=""

    for _wifi_f in \
        /system/bin/wifi-start.sh \
        /system/bin/wifi-env.sh \
        /system/bin/wifi-ns.sh \
        /system/bin/wmt_loader \
        /system/bin/wmt_launcher \
        /system/bin/wlan_assistant \
        /system/bin/wpa_supplicant \
        /system/bin/wpa_cli \
        /system/bin/wpa_cli.real \
        /system/bin/dhcptool \
        /system/bin/dhcpdbg
    do
        [ -x "${_wifi_f}" ] || _wifi_missing="${_wifi_missing} ${_wifi_f}"
    done

    for _wifi_f in \
        /system/etc/wifi/wpa_supplicant.conf \
        /vendor/etc/wifi/wpa_supplicant.conf \
        /system/etc/firmware/BT_FW.cfg \
        /system/etc/firmware/fm_cust.cfg \
        /system/etc/firmware/soc1_0_patch_mcu_2a_1_hdr.bin \
        /system/etc/firmware/soc1_0_ram_bt_2a_1_hdr.bin \
        /system/etc/firmware/soc1_0_ram_mcu_2a_1_hdr.bin \
        /system/etc/firmware/soc1_0_ram_wifi_2a_1_hdr.bin \
        /system/etc/firmware/txpowerctrl.cfg \
        /system/etc/firmware/wifi.cfg \
        /system/etc/firmware/WIFI_RAM_CODE_soc1_0_2a_1.bin \
        /system/etc/firmware/WMT_SOC.cfg \
        /system/etc/firmware/WMT.cfg
    do
        [ -r "${_wifi_f}" ] || _wifi_missing="${_wifi_missing} ${_wifi_f}"
    done

    [ -d "${WIFI_FW_DIR}" ] || _wifi_missing="${_wifi_missing} ${WIFI_FW_DIR}"
    [ -r "${WIFI_FW_DIR}/WMT_SOC.cfg" ] || _wifi_missing="${_wifi_missing} ${WIFI_FW_DIR}/WMT_SOC.cfg"

    if [ -n "${_wifi_missing}" ]; then
        echo "wifi-ns: missing required ramdisk files:${_wifi_missing}" >&2
        return 1
    fi
    return 0
}

# Mount an empty, private tmpfs over /data in this namespace and verify the
# active mount before creating anything under it.
wifi_mount_data_tmpfs() {
    [ -d /data ] || /system/bin/mkdir -p /data || return 1

    if ! /system/bin/mount -t tmpfs -o mode=0755,nosuid,nodev,noexec tmpfs /data >/dev/null 2>&1; then
        if ! /sbin/busybox mount -t tmpfs -o mode=0755,nosuid,nodev,noexec tmpfs /data >/dev/null 2>&1; then
            echo "wifi-ns: failed to mount private tmpfs on /data" >&2
            return 1
        fi
    fi

    if ! /system/bin/awk '$2 == "/data" { fs = $3 } END { exit !(fs == "tmpfs") }' /proc/mounts; then
        echo "wifi-ns: /data is not backed by a private tmpfs; refusing to touch it" >&2
        return 1
    fi
    return 0
}

wifi_prepare_data_dirs() {
    for _wifi_d in \
        /data \
        /data/misc \
        /data/misc/wifi \
        /data/vendor \
        /data/vendor/wifi \
        /data/vendor/wifi/wpa
    do
        /system/bin/mkdir -p "${_wifi_d}" || return 1
        /system/bin/chown 0:0 "${_wifi_d}" >/dev/null 2>&1 || return 1
        /system/bin/chmod 0755 "${_wifi_d}" || return 1
    done

    for _wifi_d in \
        /data/misc/wifi/sockets \
        /data/vendor/wifi/wpa/sockets \
        /data/vendor/wifi/sockets \
        /data/vendor/macwifi \
        /data/vendor/nvramwifi
    do
        /system/bin/mkdir -p "${_wifi_d}" || return 1
        wifi_chown_wifi_dir "${_wifi_d}" || return 1
        /system/bin/chmod 0770 "${_wifi_d}" || return 1
    done
    return 0
}

wifi_ensure_tmp_ctrl() {
    _wifi_tmp_root="/tmp/recovery"

    /system/bin/mkdir -p "${WIFI_CTRL_DIR}" || return 1
    for _wifi_d in "${_wifi_tmp_root}" "${WIFI_CTRL_DIR}"; do
        wifi_chown_wifi_dir "${_wifi_d}" || return 1
        /system/bin/chmod 0770 "${_wifi_d}" || return 1
    done
    return 0
}

# Read-only nvdata is optional: without it Wi-Fi calibration may be degraded,
# but the interface can still be usable.  Never fail the service over it.
wifi_ns_mount_nvdata() {
    for _wifi_d in /mnt /mnt/vendor /mnt/vendor/nvdata; do
        if ! /system/bin/mkdir -p "${_wifi_d}" >/dev/null 2>&1; then
            echo "wifi-ns: warning: cannot create ${_wifi_d}; continuing without nvdata" >&2
            return 0
        fi
        /system/bin/chown 0:0 "${_wifi_d}" >/dev/null 2>&1 || true
        /system/bin/chmod 0755 "${_wifi_d}" >/dev/null 2>&1 || true
    done

    _wifi_nvdev="/dev/block/platform/bootdevice/by-name/nvdata"
    if [ ! -b "${_wifi_nvdev}" ]; then
        _wifi_nvdev="/dev/block/bootdevice/by-name/nvdata"
    fi
    if [ ! -b "${_wifi_nvdev}" ]; then
        echo "wifi-ns: warning: nvdata block device unavailable; continuing without calibration" >&2
        return 0
    fi

    if /system/bin/mount -t ext4 -o ro,nosuid,nodev "${_wifi_nvdev}" /mnt/vendor/nvdata >/dev/null 2>&1; then
        :
    elif /sbin/busybox mount -t ext4 -o ro,nosuid,nodev "${_wifi_nvdev}" /mnt/vendor/nvdata >/dev/null 2>&1; then
        :
    else
        echo "wifi-ns: warning: could not mount nvdata read-only; continuing without calibration" >&2
    fi
    return 0
}

# Must be called from every service that uses `namespace mnt` before touching
# /data, /vendor or starting any Wi-Fi helper.
wifi_ns_setup() {
    if [ ! -x /sbin/busybox ] && [ -f /sbin/busybox ]; then
        /system/bin/chmod 0755 /sbin/busybox >/dev/null 2>&1 || true
    fi
    if [ ! -x /sbin/busybox ]; then
        echo "wifi-ns: /sbin/busybox is not executable" >&2
        return 1
    fi
    wifi_verify_tools || return 1

    wifi_make_root_private || return 1
    wifi_detach_partition_mounts || return 1
    # Re-check after detaching foreign system/vendor mounts so a ROM mount
    # that shadowed /system/bin can never provide the helpers used below.
    wifi_verify_tools || return 1
    wifi_verify_ramdisk_files || return 1
    wifi_mount_data_tmpfs || return 1
    wifi_prepare_data_dirs || return 1
    wifi_ensure_tmp_ctrl || return 1
    return 0
}
