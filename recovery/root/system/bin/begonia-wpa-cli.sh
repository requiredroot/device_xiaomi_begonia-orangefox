#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# OrangeFox invokes /system/bin/wpa_cli for its control commands and fallback
# paths. AOSP 16 wpa_cli drops to the wifi uid and creates its client socket
# in the default directory (/tmp), which is not writable by that uid in
# recovery. This wrapper:
#   * keeps /tmp/recovery/sockets owned by wifi:wifi with mode 0770;
#   * waits briefly for the supplicant control socket (max 5 s, never the old
#     240 s loop that wedged OrangeFox's GUI while holding g_supp_mutex);
#   * supplies `-s /tmp/recovery/sockets` unless the caller already did;
#   * bounds the real client with `timeout 5`.
# It never writes to stdout, which OrangeFox parses.

WPA_CLI_LOG=/tmp/recovery/wpa-cli.log

wpa_cli_log() {
    echo "[wpa-cli $$] $*" >>"${WPA_CLI_LOG}" 2>/dev/null || true
}

if [ -r /system/bin/wifi-ns.sh ]; then
    . /system/bin/wifi-ns.sh
    wifi_ensure_tmp_ctrl >/dev/null 2>&1 || true
fi

WPA_CLI_IFACE=""
WPA_CLI_CTRL_DIR=""
WPA_CLI_HAS_SOCKET_DIR=0

wpa_cli_parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --)
                break
                ;;
            -i)
                [ "$#" -ge 2 ] || break
                WPA_CLI_IFACE="$2"
                shift 2
                ;;
            -i?*)
                WPA_CLI_IFACE="${1#-i}"
                shift
                ;;
            -p)
                [ "$#" -ge 2 ] || break
                WPA_CLI_CTRL_DIR="$2"
                shift 2
                ;;
            -p?*)
                WPA_CLI_CTRL_DIR="${1#-p}"
                shift
                ;;
            -s)
                WPA_CLI_HAS_SOCKET_DIR=1
                [ "$#" -ge 2 ] || break
                shift 2
                ;;
            -s?*)
                WPA_CLI_HAS_SOCKET_DIR=1
                shift
                ;;
            -a|-g|-G|-P)
                [ "$#" -ge 2 ] || break
                shift 2
                ;;
            -?*)
                shift
                ;;
            *)
                break
                ;;
        esac
    done
}

wpa_cli_parse_args "$@"
argc=$#

if [ "${argc}" -ge 5 ] && [ -n "${WPA_CLI_IFACE}" ] && \
   [ -n "${WPA_CLI_CTRL_DIR}" ] && \
   [ ! -S "${WPA_CLI_CTRL_DIR}/${WPA_CLI_IFACE}" ]; then
    tries=0
    waited=0
    while [ ! -S "${WPA_CLI_CTRL_DIR}/${WPA_CLI_IFACE}" ] && [ "${tries}" -lt 20 ]; do
        up="$(/system/bin/getprop sys.fox.wlan.up 2>/dev/null)"
        svc="$(/system/bin/getprop init.svc.wpa_supplicant 2>/dev/null)"
        if [ "${up}" != "1" ] && [ "${svc}" != "running" ] && [ "${svc}" != "restarting" ]; then
            break
        fi
        tries=$((tries + 1))
        waited=1
        /system/bin/sleep 0.25
    done
    if [ "${waited}" -eq 1 ]; then
        if [ -S "${WPA_CLI_CTRL_DIR}/${WPA_CLI_IFACE}" ]; then
            wpa_cli_log "control socket appeared after ${tries} polls"
        else
            wpa_cli_log "control socket missing after ${tries} polls (max 5 s); up=${up} svc=${svc}"
        fi
    fi
fi

if [ "${WPA_CLI_HAS_SOCKET_DIR}" -eq 0 ]; then
    exec /system/bin/timeout 5 /system/bin/wpa_cli.real -s /tmp/recovery/sockets "$@"
fi
exec /system/bin/timeout 5 /system/bin/wpa_cli.real "$@"
