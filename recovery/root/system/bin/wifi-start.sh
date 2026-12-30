#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Bring up the self-contained MediaTek WMT/WLAN stack inside the private
# mount namespace of the OrangeFox `wpa_supplicant` init service, then exec
# the real wpa_supplicant. init reports the service as running as soon as
# this script starts, so OrangeFox's 20 s StartInitSupplicantService() wait
# does not expire during the (potentially much longer) hardware bring-up.

exec >>/tmp/wifi-start.log 2>&1

PATH=/sbin:/system/bin
export PATH

. /system/bin/wifi-ns.sh

log() {
    echo "[wifi-start] $*"
}

loader_log_success() {
    if [ -f "${WIFI_LOADER_LOG}" ] && \
       /system/bin/grep -Eq 'driver\.ready.*yes.*succeed|set property.*to yes succeed' "${WIFI_LOADER_LOG}" 2>/dev/null; then
        return 0
    fi
    if /system/bin/logcat -d -v brief -s wmt_loader 2>/dev/null | \
       /system/bin/grep -Eq 'driver\.ready.*yes.*succeed|set property.*to yes succeed'; then
        return 0
    fi
    return 1
}

# Wait for the netdev directory in quarter-second steps; $1 is the number of
# tries (80 tries = 20 s).
wait_for_wlan0() {
    _wlimit="$1"
    _wtries=0
    while [ ! -d "/sys/class/net/${WIFI_IFACE}" ]; do
        if [ "${_wtries}" -ge "${_wlimit}" ]; then
            return 1
        fi
        _wtries=$((_wtries + 1))
        sleep 0.25
    done
    return 0
}

if ! wifi_ns_setup; then
    log "namespace setup failed; aborting"
    exit 1
fi
wifi_ns_mount_nvdata

if ! wifi_ensure_tmp_ctrl; then
    log "failed to prepare ${WIFI_CTRL_DIR}; aborting"
    exit 1
fi
rm -f "${WIFI_CTRL_DIR}/${WIFI_IFACE}"

if ! wifi_verify_ramdisk_files; then
    log "ramdisk WLAN files are incomplete; aborting"
    exit 1
fi

fast_path=0
if [ -e "${WIFI_READY_MARKER}" ] && [ -d "/sys/class/net/${WIFI_IFACE}" ]; then
    fast_path=1
    log "${WIFI_IFACE} already present and WMT marked ready; skipping bring-up"
elif [ ! -d "/sys/class/net/${WIFI_IFACE}" ]; then
    rm -f "${WIFI_READY_MARKER}"
fi

if [ "${fast_path}" -ne 1 ]; then
    log "starting WLAN hardware bring-up"

    if [ "$(getprop vendor.connsys.driver.ready 2>/dev/null)" = "yes" ] || \
       [ -e "${WIFI_LOADED_MARKER}" ]; then
        log "WMT loader already completed; skipping"
    else
        rm -f "${WIFI_LOADED_MARKER}"
        loader_ok=0
        attempt=0
        while [ "${attempt}" -lt 3 ]; do
            attempt=$((attempt + 1))
            log "running wmt_loader (attempt ${attempt}/3)"
            rm -f "${WIFI_LOADER_LOG}"
            /system/bin/timeout 30 /system/bin/wmt_loader >>"${WIFI_LOADER_LOG}" 2>&1
            rc=$?
            prop="$(getprop vendor.connsys.driver.ready 2>/dev/null)"
            if [ "${prop}" = "yes" ]; then
                loader_ok=1
                break
            fi
            if [ "${rc}" -eq 0 ] && loader_log_success; then
                loader_ok=1
                break
            fi
            log "wmt_loader attempt ${attempt} failed (rc=${rc}, ready=${prop})"
            sleep 2
        done

        if [ "${loader_ok}" -ne 1 ]; then
            log "WMT loader failed after 3 attempts"
            log "--- ${WIFI_LOADER_LOG} ---"
            cat "${WIFI_LOADER_LOG}" 2>/dev/null
            log "--- wmt_loader logcat ---"
            logcat -d -v brief -s wmt_loader 2>/dev/null | tail -n 80
            log "--- properties ---"
            getprop 2>/dev/null | grep -E 'connsys|wmt|wlan' || true
            log "--- devices ---"
            ls -l /dev/wmtdetect /dev/stpwmt /dev/wmtWifi /dev/fw_log_wmt /dev/fw_log_wifi 2>&1
            log "--- processes ---"
            ps -A 2>/dev/null | grep -E 'wmt|wlan|wpa' || true
            rm -f "${WIFI_READY_MARKER}" "${WIFI_LOADED_MARKER}"
            exit 1
        fi
        log "WMT loader completed successfully"
        touch "${WIFI_LOADED_MARKER}"
    fi

    launcher_state="$(getprop init.svc.wmt-launcher 2>/dev/null)"
    if [ "${launcher_state}" != "running" ] && ! pidof wmt_launcher >/dev/null 2>&1; then
        log "starting wmt-launcher service"
        setprop ctl.start wmt-launcher
    else
        log "wmt-launcher already running (state=${launcher_state})"
    fi
    sleep 2

    assistant_state="$(getprop init.svc.wlan-assistant 2>/dev/null)"
    if [ "${assistant_state}" != "running" ] && ! pidof wlan_assistant >/dev/null 2>&1; then
        log "starting wlan-assistant service"
        setprop ctl.start wlan-assistant
    else
        log "wlan-assistant already running (state=${assistant_state})"
    fi

    power_ok=0
    attempt=0
    while [ "${attempt}" -lt 4 ]; do
        attempt=$((attempt + 1))
        if [ ! -e /dev/wmtWifi ]; then
            log "/dev/wmtWifi missing (attempt ${attempt}/4)"
            sleep 3
            continue
        fi
        log "writing 1 to /dev/wmtWifi (attempt ${attempt}/4)"
        if /system/bin/timeout 45 /system/bin/sh -c "printf '1' > /dev/wmtWifi"; then
            power_ok=1
            break
        fi
        log "/dev/wmtWifi power write failed (attempt ${attempt}/4)"
        sleep 3
    done
    if [ "${power_ok}" -ne 1 ]; then
        log "warning: /dev/wmtWifi power write did not succeed; continuing"
    fi

    if ! wait_for_wlan0 80; then
        log "warning: ${WIFI_IFACE} did not appear within 20 s; restarting wlan-assistant once"
        setprop ctl.stop wlan-assistant
        stopped_tries=0
        while [ "$(getprop init.svc.wlan-assistant 2>/dev/null)" != "stopped" ] && \
              [ "${stopped_tries}" -lt 20 ]; do
            stopped_tries=$((stopped_tries + 1))
            sleep 0.25
        done
        setprop ctl.start wlan-assistant

        if ! wait_for_wlan0 20; then
            log "ERROR: ${WIFI_IFACE} still missing after restarting wlan-assistant"
            log "--- init service states ---"
            log "wpa_supplicant=$(getprop init.svc.wpa_supplicant 2>/dev/null)"
            log "wmt-launcher=$(getprop init.svc.wmt-launcher 2>/dev/null)"
            log "wlan-assistant=$(getprop init.svc.wlan-assistant 2>/dev/null)"
            log "--- properties ---"
            getprop 2>/dev/null | grep -Ei 'connsys|wmt|wlan' || true
            log "--- devices ---"
            ls -l /dev/wmtdetect /dev/stpwmt /dev/wmtWifi /dev/fw_log_wmt /dev/fw_log_wifi 2>&1
            log "--- /sys/class/net ---"
            ls /sys/class/net 2>&1
            log "--- dmesg tail ---"
            dmesg 2>/dev/null | tail -n 120
            log "--- logcat tail ---"
            logcat -d -v brief 2>/dev/null | tail -n 160
            rm -f "${WIFI_READY_MARKER}"
            exit 1
        fi
    fi
    log "${WIFI_IFACE} is present"
fi

if ! /system/bin/ifconfig "${WIFI_IFACE}" up; then
    log "ifconfig ${WIFI_IFACE} up failed"
    rm -f "${WIFI_READY_MARKER}"
    exit 1
fi

# Re-assert the shared control socket directory permissions before exec:
# recovery init uses umask(077), and OrangeFox itself may have created
# /tmp/recovery as root:root 0700 before triggering this service.
if ! wifi_ensure_tmp_ctrl; then
    log "failed to re-prepare ${WIFI_CTRL_DIR}; aborting"
    rm -f "${WIFI_READY_MARKER}"
    exit 1
fi
rm -f "${WIFI_CTRL_DIR}/${WIFI_IFACE}"
touch "${WIFI_READY_MARKER}"

supplicant_running() {
    _supp_pid="$1"
    [ -r "/proc/${_supp_pid}/stat" ] || return 1
    _supp_state="$(/system/bin/awk '{print $3}' "/proc/${_supp_pid}/stat" 2>/dev/null)"
    [ -n "${_supp_state}" ] && [ "${_supp_state}" != "Z" ] && [ "${_supp_state}" != "X" ]
}

log_supplicant_diagnostics() {
    _diag_pid="$1"
    log "--- wpa_supplicant diagnostics ---"
    log "init.svc.wpa_supplicant=$(getprop init.svc.wpa_supplicant 2>/dev/null)"
    log "sys.fox.wlan.up=$(getprop sys.fox.wlan.up 2>/dev/null)"
    log "init.svc.wmt-launcher=$(getprop init.svc.wmt-launcher 2>/dev/null)"
    log "init.svc.wlan-assistant=$(getprop init.svc.wlan-assistant 2>/dev/null)"
    log "vendor.connsys.driver.ready=$(getprop vendor.connsys.driver.ready 2>/dev/null)"
    if [ -n "${_diag_pid}" ] && [ -r "/proc/${_diag_pid}/stat" ]; then
        log "wpa_supplicant pid=${_diag_pid} stat=$(cat "/proc/${_diag_pid}/stat" 2>/dev/null)"
    else
        log "wpa_supplicant pid=${_diag_pid:-unknown} not present"
    fi
    log "--- socket directory ---"
    ls -ld /tmp /tmp/recovery "${WIFI_CTRL_DIR}" 2>&1 || true
    ls -la "${WIFI_CTRL_DIR}" 2>&1 || true
    log "--- /tmp mounts (service namespace) ---"
    grep -E ' /tmp( |/) ' /proc/self/mountinfo 2>/dev/null || true
    log "--- /tmp mounts (main namespace, pid 1) ---"
    grep -E ' /tmp( |/) ' /proc/1/mountinfo 2>/dev/null || true
    log "--- WLAN processes ---"
    ps -A 2>/dev/null | grep -E 'wpa_supplicant|wmt_launcher|wlan_assistant' || true
    log "--- dmesg tail ---"
    dmesg 2>/dev/null | tail -n 80
}

SUPP_PID=""
supplicant_stop() {
    log "received termination signal; stopping wpa_supplicant"
    if [ -n "${SUPP_PID}" ] && supplicant_running "${SUPP_PID}"; then
        kill -TERM "${SUPP_PID}" 2>/dev/null || true
        wait "${SUPP_PID}" 2>/dev/null
    fi
    exit 0
}
trap supplicant_stop TERM INT

log "starting wpa_supplicant on ${WIFI_IFACE}"
/system/bin/wpa_supplicant -Dnl80211 -i "${WIFI_IFACE}" -O"${WIFI_CTRL_DIR}" -c "${WIFI_CONF}" &
SUPP_PID=$!
log "wpa_supplicant started as pid ${SUPP_PID}"

socket_ready=0
socket_tries=0
while [ "${socket_tries}" -lt 80 ]; do
    if [ -S "${WIFI_CTRL_DIR}/${WIFI_IFACE}" ]; then
        socket_ready=1
        break
    fi
    if ! supplicant_running "${SUPP_PID}"; then
        break
    fi
    socket_tries=$((socket_tries + 1))
    sleep 0.25
done

if [ "${socket_ready}" -eq 1 ]; then
    log "control socket ready after ${socket_tries} polls: ${WIFI_CTRL_DIR}/${WIFI_IFACE}"
    ls -l "${WIFI_CTRL_DIR}/${WIFI_IFACE}" 2>&1 || true
else
    log "ERROR: control socket ${WIFI_CTRL_DIR}/${WIFI_IFACE} not ready after ${socket_tries} polls"
    log_supplicant_diagnostics "${SUPP_PID}"
fi

while supplicant_running "${SUPP_PID}"; do
    sleep 0.5
    if [ "${socket_ready}" -eq 0 ] && [ -S "${WIFI_CTRL_DIR}/${WIFI_IFACE}" ]; then
        socket_ready=1
        log "control socket appeared later: ${WIFI_CTRL_DIR}/${WIFI_IFACE}"
        ls -l "${WIFI_CTRL_DIR}/${WIFI_IFACE}" 2>&1 || true
    fi
done

wait "${SUPP_PID}"
supp_rc=$?
log "wpa_supplicant exited with status ${supp_rc}"
if [ "${socket_ready}" -ne 1 ]; then
    log "control socket was never created"
fi
exit "${supp_rc}"
