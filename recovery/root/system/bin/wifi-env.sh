#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Run a MediaTek WLAN helper inside the private mount namespace of its init
# service: isolate system/vendor mounts, prepare a private /data tmpfs, then
# exec the requested program. Usage: wifi-env.sh <program> [args...]

if [ "$#" -lt 1 ]; then
    echo "wifi-env: usage: wifi-env.sh <program> [args...]" >&2
    exit 1
fi

prog="$1"
exec >>"/tmp/wifi-${prog##*/}.log" 2>&1

echo "=== wifi-env: starting ${prog##*/} $* ==="

PATH=/sbin:/system/bin
export PATH

. /system/bin/wifi-ns.sh

if ! wifi_ns_setup; then
    echo "wifi-env: namespace setup failed; aborting ${prog##*/}" >&2
    exit 1
fi

# nvdata is optional; wifi_ns_mount_nvdata warns and returns success if it
# is unavailable.
wifi_ns_mount_nvdata

echo "=== wifi-env: exec $* ==="
exec "$@"
