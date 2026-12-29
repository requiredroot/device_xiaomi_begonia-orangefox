#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Wrap AOSP dhcpdbg (installed as /system/bin/dhcptool) so OrangeFox receives
# net.<iface>.ipaddress, net.<iface>.gateway, net.<iface>.dns* and
# /etc/resolv.conf synchronously when a lease is acquired.

/system/bin/dhcpdbg "$@"
rc=$?
[ "${rc}" -eq 0 ] || exit "${rc}"

iface="${1:-wlan0}"

ip_address="$(/system/bin/ifconfig "${iface}" 2>/dev/null | /system/bin/awk '
    /inet / {
        for (i = 1; i <= NF; ++i) {
            value = $i
            sub(/^addr:/, "", value)
            sub(/\/.*$/, "", value)
            if (value ~ /^[0-9][0-9]*[.][0-9][0-9]*[.][0-9][0-9]*[.][0-9][0-9]*$/) {
                print value
                exit
            }
        }
    }')"
[ -n "${ip_address}" ] && /system/bin/setprop "net.${iface}.ipaddress" "${ip_address}"

gateway_hex="$(/system/bin/awk -v iface="${iface}" '
    NR > 1 && $1 == iface && $2 == "00000000" { print $3; exit }
' /proc/net/route 2>/dev/null)"
gateway=""
case "${gateway_hex}" in
    [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])
        byte1="$(/system/bin/printf '%d' "0x${gateway_hex#??????}")"
        upper="${gateway_hex%??}"
        byte2="$(/system/bin/printf '%d' "0x${upper#????}")"
        upper="${gateway_hex%????}"
        byte3="$(/system/bin/printf '%d' "0x${upper#??}")"
        byte4="$(/system/bin/printf '%d' "0x${gateway_hex%??????}")"
        gateway="${byte1}.${byte2}.${byte3}.${byte4}"
        ;;
esac
[ -n "${gateway}" ] && /system/bin/setprop "net.${iface}.gateway" "${gateway}"

dns1="$(/system/bin/getprop "net.${iface}.dns1")"
[ -n "${dns1}" ] || dns1="${gateway}"
dns2="$(/system/bin/getprop "net.${iface}.dns2")"
[ -n "${dns1}" ] && /system/bin/setprop "net.${iface}.dns1" "${dns1}"

# Recovery's /etc is a symlink to /system/etc in the ramdisk rootfs. If the
# user has mounted the real /system partition read-only at that path, this
# write fails while the net.* DNS properties above still stand; keep the
# failure local and report it in /tmp/dhcptool.log.
tmp_resolv=/etc/resolv.conf.tmp
if ( : > "${tmp_resolv}" ) 2>/dev/null; then
    [ -n "${dns1}" ] && echo "nameserver ${dns1}" >> "${tmp_resolv}"
    [ -n "${dns2}" ] && [ "${dns2}" != "${dns1}" ] &&
        echo "nameserver ${dns2}" >> "${tmp_resolv}"
    /system/bin/chmod 0644 "${tmp_resolv}" 2>/dev/null || true
    if ! /system/bin/mv -f "${tmp_resolv}" /etc/resolv.conf 2>/dev/null; then
        rm -f "${tmp_resolv}" 2>/dev/null || true
        echo "begonia-dhcptool: warning: could not install /etc/resolv.conf" >&2
    fi
else
    echo "begonia-dhcptool: warning: /etc is not writable; skipping /etc/resolv.conf" >&2
fi

exit 0
