#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

if [[ ${FOX_BUILD_DEVICE:-} == begonia ]]; then
    # Ship OrangeFox's BusyBox binary at /sbin/busybox; the Wi-Fi namespace
    # setup needs its mount --make-rprivate / and umount helpers.
    export FOX_USE_BUSYBOX_BINARY=1
fi
