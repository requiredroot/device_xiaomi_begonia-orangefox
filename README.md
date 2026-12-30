# OrangeFox R12.0 Recovery for Redmi Note 8 Pro (`begonia`)

Device tree for building **OrangeFox Recovery R12.0** for the Xiaomi Redmi
Note 8 Pro (codenamed **begonia**, MediaTek Helio G90T / MT6785) on
**Android 16 (`fox_16.0`)** with the **official OrangeFox WLAN stack**
(`fox_16.0_wifidev`, `OF_ENABLE_WLAN := 1`) and the full OrangeFox Wi-Fi UI.

| Basic                   | Spec Sheet                                              |
| -----------------------:|:--------------------------------------------------------|
| CPU                     | Octa-core Helio G90T (MT6785)                           |
| GPU                     | Mali-G76 MC4                                            |
| Memory                  | 6/8 GB RAM                                              |
| Storage                 | 64/128/256 GB                                           |
| Shipped Android Version | 9.0                                                     |
| Display                 | 1080 x 2340 pixels, 19.5:9 ratio                        |

## Status

- Target: OrangeFox R12.0, Android 16 manifest (`fox_16.0`), recovery-only
  (A-only device, no A/B slots, no `vendor_boot`).
- Wi-Fi: official OrangeFox `bootable/Recovery` WLAN code from the
  `fox_16.0_wifidev` branch, enabled by `OF_ENABLE_WLAN := 1` in
  `fox_begonia.mk`. This provides the stock OrangeFox WLAN page, status-bar
  icon and saved-network UI. There is no custom shell-script Wi-Fi, no
  FoxWeb/Links2/browser workaround and no `curl` dependency.
- Mount isolation: the Wi-Fi helpers and supplicant run in private mount
  namespaces. Wi-Fi never mounts or modifies `/system`, `/vendor`, `/product`,
  `/system_ext`, `/odm` or `/data` in recovery's main namespace.
- Kernel: prebuilt Linux 7.4 (`7.4.0-begonia+`) packed as
  bootstub + ARM64 Image + product-tree begonia DTB in `prebuilt/Image.gz`,
  with MediaTek CONSYS/WMT/WLAN drivers built in (see
  [`docs/KERNEL.md`](docs/KERNEL.md)). The vendor DTB and DTBO remain the
  external boot sections (`prebuilt/dtb/mtk.dtb`, `prebuilt/dtbo.img`).
- Ramdisk compression: LZMA (`OF_USE_LZMA_COMPRESSION := 1`), supported by
  the 7.4 kernel's `CONFIG_RD_LZMA=y`, keeping the recovery image within the
  64 MiB partition budget.
- Partition layout: one recovery image for both non-dynamic (physical
  `system`/`vendor`) and dynamic (`super`/logical) begonia layouts; see
  `recovery/root/system/etc/recovery.fstab`.

### Not yet validated on hardware

This tree is built in CI; the following still need a physical begonia tester:

- Actual WMT firmware load, `wlan0` creation, scan/association/DHCP and the
  official OrangeFox Wi-Fi UI on Android 16. A physical test of the
  20261230 release `-5` reached the supplicant start step (WMT loader,
  launcher, assistant and `wlan0` all succeeded), but the control socket
  never appeared and the 240 s `wpa_cli` wrapper wait froze the UI. The
  `wifi:wifi` socket ownership, unset `ctrl_interface_group`, 5 s bounded
  wrapper and child-process diagnostics above address that failure and have
  not themselves been tested on hardware yet.
- Runtime behaviour of the private mount namespaces on the device. The new
  diagnostics log `/tmp` mountinfo for both the service namespace and the
  main namespace so any remaining visibility issue can be identified.
- Decryption/FBE on Android 16 with real encrypted data. The build includes
  the vold FBE v1/v2 patches (see [Decryption](#decryption-fbe-v1-and-v2)),
  but password/keymaster unlock still needs a physical tester. A physical
  report on the 20261230 build found that recovery never loaded the ROM's
  FBE v1 `/vendor/etc/fstab.mt6785` and logged `Unable to parse vendor
  fstab`; the `GetFstabPath()` fallback patch addresses that lookup, but a
  fresh physical unlock test is required.
- Linux 7.4 kernel in recovery: the payload is statically verified in CI,
  and the user-reported Android boot is not a replacement for a physical
  OrangeFox test (boot, display, touch, USB/adb, Wi-Fi, FBE v1/v2 unlock).

A physical test of OrangeFox release `-5` also confirmed that Wi-Fi
bring-up is a pure userspace/freeze issue: `wifi-start.log` reached the
supplicant start line after successful WMT bring-up, the GUI blocked on
`g_supp_mutex`, and `dmesg` showed no kernel panic, oops or watchdog reset
before the user force-rebooted. `last_kmsg`/`pstore` in that log set came
from an older unrelated boot.

## Branches

| Branch | Notes |
| --- | --- |
| `kernel-7.4` | Active branch. Android 16 `fox_16.0` + official WLAN (`fox_16.0_wifidev`) + packed Linux 7.4 kernel payload and LZMA ramdisk. |
| `fox_16.0_wifi` | Previous branch. Same OrangeFox/WLAN/FBE/fstab fixes with the 4.14 prebuilt kernel and gzip ramdisk. |

The old Android 12 based branches (`twrp-12.1`, `unified`, `wifi-browser`,
`foxwifi`/FoxWeb/Links2/`foxadb` and bundled `curl`/CA files) are retired.

## Self-contained WLAN design

Everything Wi-Fi needs is packed into the recovery ramdisk:

- `/system/bin/wmt_loader`, `/system/bin/wmt_launcher`,
  `/system/bin/wlan_assistant` — MediaTek WMT/WLAN userspace binaries from
  the WuXing90 begonia device/vendor trees.
- `/system/etc/firmware/` — the begonia WMT/Wi-Fi firmware set
  (`WMT_SOC.cfg`, `WMT.cfg` copy, `WIFI_RAM_CODE_soc1_0_2a_1.bin`,
  `soc1_0_*_2a_1_hdr.bin`, `wifi.cfg`, `txpowerctrl.cfg`, `BT_FW.cfg`,
  `fm_cust.cfg`). `/vendor/firmware` is a symlink to
  `/system/etc/firmware`, so the exact path `/vendor/firmware/` resolves
  inside the ramdisk after the ROM vendor mount is detached.
- `/system/etc/wifi/wpa_supplicant.conf` and
  `/vendor/etc/wifi/wpa_supplicant.conf` — identical configs using
  `ctrl_interface=/tmp/recovery/sockets`, `ap_scan=1`, `pmf=1`, `sae_pwe=2`,
  `p2p_disabled=1`. `ctrl_interface_group` is intentionally **unset**: AOSP 16
  `wpa_supplicant` drops to uid 1010 with only `CAP_NET_ADMIN|CAP_NET_RAW`
  before `lchown()`-ing its control directory/socket, so a configured group
  makes startup abort with `EPERM` unless the directory is already owned by
  uid 1010.
- `wpa_supplicant`/`wpa_cli`/`dhcpdbg` and their libraries are supplied by
  the official OrangeFox WLAN block from `fox_16.0_wifidev`, built from
  AOSP 16 `external/wpa_supplicant_8` and `system/core/libnetutils`.

### Mount/namespace isolation

`init.recovery.wifi.rc` starts `wpa_supplicant`, `wmt-launcher` and
`wlan-assistant` with `namespace mnt` (root user, no `capabilities` line so
init's full capability set is retained):

1. `wifi-ns.sh::wifi_ns_setup` makes `/` recursively private
   (`/sbin/busybox mount --make-rprivate /`, with a Toybox fallback) and
   verifies in `/proc/self/mountinfo` that no `shared:`/`master:` propagation
   remains. It fails closed.
2. Any mount at or under `/vendor`, `/vendor_dlkm`, `/system`, `/system_ext`,
   `/product`, `/odm`, `/odm_dlkm` is lazily detached deepest-first in that
   private namespace (boundary matched, so `/system_root` is untouched).
   It fails closed if a mount cannot be detached or survives.
3. A private tmpfs is mounted on `/data` in that namespace and verified in
   `/proc/mounts` before any Wi-Fi directory is created. A skeleton of
   `misc/wifi` and `vendor/wifi`/`nvramwifi`/`macwifi` directories is
   created there with `root:wifi` (`0:1010`) sockets directories.
4. `nvdata` is optionally mounted **read-only** at `/mnt/vendor/nvdata` for
   `wlan_assistant` calibration; missing/failed `nvdata` only logs a warning.
5. `/tmp/recovery` and `/tmp/recovery/sockets` are re-created as
   `wifi:wifi` (`1010:1010`) mode `0770` before supplicant exec and by the
   `wpa_cli` wrapper, because AOSP 16 `wpa_supplicant`/`wpa_cli` drop to
   uid/gid 1010 after startup while recovery init uses `umask(077)`.

Bring-up in `wifi-start.sh` (service `wpa_supplicant`):

- Runs `wmt_loader` (up to 3 attempts, 30 s timeout each) until
  `vendor.connsys.driver.ready=yes`.
- Starts `wmt-launcher` (`wmt_launcher -p /vendor/firmware/ -o 1`) and
  `wlan-assistant` as separate init services in their own private mount
  namespaces.
- Powers on Wi-Fi by writing `1` to `/dev/wmtWifi`, waits for `wlan0`
  (restarting `wlan-assistant` once if needed), brings `wlan0` up and then
  starts `/system/bin/wpa_supplicant -Dnl80211 -i wlan0 -O/tmp/recovery/sockets -c /system/etc/wifi/wpa_supplicant.conf`
  as a child instead of `exec`-ing it.
- Polls up to 20 s for `/tmp/recovery/sockets/wlan0` while checking the child
  through `/proc/<pid>/stat`, logs the socket, ownership and service state,
  traps `TERM`/`INT` to stop the child, and records the supplicant exit
  status. If the socket never appears, it also logs socket-directory and
  `/tmp` mountinfo from both this service namespace and the main namespace
  (`/proc/1/mountinfo`), `ps`, properties and `dmesg` so the next test can
  distinguish an aborted supplicant from a namespace visibility problem.
- Re-enabling Wi-Fi after a stop uses a fast path when `/tmp/recovery/.wmt-ready`
  and `/sys/class/net/wlan0` still exist.

The `wpa_cli` wrapper (`begonia-wpa-cli.sh`, installed as
`/system/bin/wpa_cli` with the real binary at `wpa_cli.real`) waits at most
5 s (20 × 0.25 s) for the control socket while bring-up is active instead of
the previous 240 s loop that could hold OrangeFox's `g_supp_mutex` and freeze
the GUI. It injects `-s /tmp/recovery/sockets` so the unprivileged client
socket is created in a wifi-writable directory, wraps the real client in
`timeout 5`, and writes diagnostics to `/tmp/recovery/wpa-cli.log`.
The `dhcptool` wrapper (`begonia-dhcptool.sh`) runs `dhcpdbg` and exports
`net.<iface>.ipaddress`, `.gateway`, `.dns1` and writes `/etc/resolv.conf`.
Recovery's `/etc` is a symlink to `/system/etc`; if a real ROM `/system`
mount is read-only, the `/etc/resolv.conf` write fails as a local warning
while the `net.*` properties are still set.

### A-only slot configuration

begonia has no A/B slots. `device.mk` keeps
`PRODUCT_USE_DYNAMIC_PARTITIONS := true` for the retrofitted A-only `super`
layout, while `BoardConfig.mk` sets `AB_OTA_UPDATER := false` explicitly so
the build emits `ro.build.ab_update=false` together with
`ro.boot.dynamic_partitions=true`. Without the explicit false, the Android 16
build system defaults `AB_OTA_UPDATER` to `true` and OrangeFox shows A/B slot
controls on an A-only device. CI verifies both properties in the generated
`recovery/root/prop.default`.

### Logs for Wi-Fi debugging

On the device (recovery terminal or `adb shell`):

```sh
cat /tmp/wifi-start.log
cat /tmp/recovery/wpa-cli.log
cat /tmp/wifi-wmt_launcher.log
cat /tmp/wifi-wlan_assistant.log
cat /tmp/recovery/wmt-loader.log
cat /tmp/dhcptool.log
ls -la /tmp/recovery/sockets
getprop | grep -Ei 'connsys|wmt|wlan|net\.wlan'
getprop init.svc.wpa_supplicant
getprop init.svc.wmt-launcher
getprop init.svc.wlan-assistant
ifconfig wlan0
cat /proc/net/route
dmesg | tail -n 200
logcat -d -v brief | tail -n 300
```

## Building in GitHub Actions

The workflow is `.github/workflows/build_orangefox.yml` in this repository. It
runs monthly (`schedule`) and can be triggered manually with
`workflow_dispatch`. Defaults target `fox_16.0` + official WLAN, device tree
`requiredroot/device_xiaomi_begonia-orangefox` branch `kernel-7.4`,
device path `device/xiaomi/begonia`, `BUILD_TARGET=recovery`.

The workflow:

1. Syncs the OrangeFox `fox_16.0` manifest and applies the local manifest
   `fox_16.0_wifi.xml`, which extends `bootable/Recovery` at
   `bootable/recovery` to the `fox_16.0_wifidev` branch.
2. Reuses the checked-out device repository when the requested device tree
   URL/branch matches the workflow run, and clones it otherwise.
3. Verifies the packed Linux 7.4 kernel payload with
   `scripts/verify_prebuilt_kernel.py` (size/SHA-256, bootstub, ARM64 Image
   header/banner, required strings, embedded product DTB and bootargs).
4. Applies `scripts/patch_vold_dynamic_fbe.py` to `system/vold/FsCrypt.cpp`
   so recovery vold supports runtime FBE v1/v2 decryption and creates the
   missing `/data/misc/vold` parents in recovery.
5. Applies `scripts/patch_recovery_fstab_lookup.py` to
   `bootable/recovery/twrp-functions.cpp` so recovery finds the installed
   ROM's `/vendor/etc/fstab.<hardware>` even when `androidboot.hardware` and
   the `ro.boot.*` properties are absent (begonia exposes `ro.hardware=mt6785`
   and `ro.mediatek.platform=MT6785` instead).
6. Builds `recoveryimage` with `OF_ENABLE_WLAN=1` and the LZMA ramdisk.
7. Publishes the image and OrangeFox zip (plus checksums) to a GitHub Release
   named `begonia-16.0-wifi-<date>` (or `-<run_number>` on collisions).

## Manual build

```sh
mkdir -p orangefox && cd orangefox
repo init --depth=1 -u https://gitlab.com/OrangeFox/Manifest.git -b fox_16.0
mkdir -p .repo/local_manifests
cp /path/to/begonia/fox_16.0_wifi.xml .repo/local_manifests/
repo sync -c --no-clone-bundle --no-tags -j"$(nproc --all)"
rm -rf .repo

git clone -b kernel-7.4 \
    https://github.com/requiredroot/device_xiaomi_begonia-orangefox.git \
    device/xiaomi/begonia

export ALLOW_MISSING_DEPENDENCIES=true
# Export before envsetup.sh so vendorsetup.sh enables the BusyBox binary
# (wifi-ns.sh needs /sbin/busybox for private mounts and lazy umount).
export FOX_BUILD_DEVICE=begonia
source build/envsetup.sh
lunch twrp_begonia-bp2a-eng    # or another combo offered by `lunch`
mka recoveryimage -j"$(nproc --all)"
```

The CI workflow tries the Android 16 lunch suffixes `bp2a-eng`, `bp3a-eng`,
`bp4a-eng`, `bp1a-eng`, `trunk_staging-eng` and `eng` automatically; use the
same suffix locally that `lunch` offers. The device tree expects
`fox_16.0_wifi.xml` to have switched `bootable/recovery` to
`fox_16.0_wifidev`. `OF_USE_LZMA_COMPRESSION := 1` is enabled in
`fox_begonia.mk`; the Linux 7.4 kernel has `CONFIG_RD_LZMA=y`. Run
`python3 scripts/verify_prebuilt_kernel.py prebuilt/Image.gz` after changing
the prebuilt payload.

Outputs are under `out/target/product/begonia/` (for example
`OrangeFox-R12.0-Unofficial-begonia.img`, `OrangeFox-R12.0-Unofficial-begonia.zip`
and `recovery.img`).

## Flashing and testing

```sh
fastboot flash recovery OrangeFox-R12.0-Unofficial-begonia.img
```

- begonia is A-only: recovery lives in its own `recovery` partition. Do
  **not** flash this image to `boot`, `vendor_boot` or `super`.
- Alternatively flash the OrangeFox `.zip` from an existing custom recovery.
- Boot to recovery (Volume Up + Power, or `adb reboot recovery` from a
  running system). Enable Wi-Fi from the OrangeFox WLAN page; the status-bar
  icon, network list, connect/DHCP flow and saved networks are the stock
  OrangeFox `fox_16.0_wifidev` implementation.
- After testing, capture the logs listed above before rebooting so any WLAN
  bring-up issue can be diagnosed.

## Decryption (FBE v1 and v2)

The recovery no longer relies on one hard-coded FBE generation:

1. TWRP parses the installed ROM's `/vendor/etc/fstab.<hardware>` for `/data`
   and `/metadata` and copies it to `/etc/additional.fstab`. That ROM-side
   fstab is the authoritative source for the policy version, metadata
   encryption, key directory and wrapped-key flags; the lines in
   `recovery.fstab` are only a fallback. Because recovery on begonia has no
   `androidboot.hardware`/`ro.boot.*` bootconfig, the workflow patches
   `GetFstabPath()` to also try `ro.hardware`, `ro.mediatek.platform` and
   other normal properties, then scan `/odm/etc`, `/vendor/etc`, `/system/etc`
   and `/` for an `fstab.*` containing a `/data` entry. The earlier 20261230
   build missed this fallback and logged `Unable to parse vendor fstab`.
2. The build workflow patches `system/vold/FsCrypt.cpp` via
   `scripts/patch_vold_dynamic_fbe.py`:
   - vold reads `/etc/additional.fstab` for the `/data` file encryption
     options instead of only the recovery fallback fstab.
   - vold inspects the policy actually installed on `/data/misc`. A v1 policy
     is normalized to vold's version 1 and disables v2-only hardware-wrapped
     keys and `IV_INO_LBLK_32`; v2 keeps the ROM's v2/metadata options.
   - the detected policy version is cached for the session.
   - vold creates `/data/misc` (01771 `system:misc`) and `/data/misc/vold`
     (0700 `root:root`) before `fscrypt_init_user0()` prepares
     `/data/misc/vold/user_keys`; recovery mounts `/data` without Android
     init having created those parents.
   - the wrapped-key retry path updates `s_data_options` (not the unused
     volume options) and is disabled for v1 policies.
3. Metadata-encrypted ROMs use the same `/etc/additional.fstab` in
   `MetadataCrypt` (`fscrypt_mount_metadata_encrypted`), supporting Android 16
   FBE v2 ROMs with metadata and wrapped keys.

This is the same runtime FBE v1/v2 design that is proven in the
`methylphetamine` OrangeFox 12.1 build, ported to the Android 16 `fox_16.0`
vold layout. A ROM's vendor fstab still has to describe its own crypto layout
correctly; recovery cannot recover a key that neither keymaster nor the ROM
metadata provides.

## Known limitations

- The WLAN hardware flow (WMT loader/launcher, `/dev/wmtWifi`, `wlan0`,
  nl80211, firmware compatibility) and the network namespace logic have not
  yet been exercised on a real begonia.
- The Linux 7.4 kernel payload is statically verified in CI but not yet
  tested in OrangeFox on a physical begonia; the user-reported Android boot
  does not cover recovery display/touch/WLAN/FBE behaviour. The kernel source
  repository is private with Actions blocked by billing, so the binary cannot
  be rebuilt in this public workflow yet.
- Decryption logic is built and verified at build time, but password/keymaster
  unlock on both FBE v1 and FBE v2 data still needs a physical begonia tester.
- `/etc/resolv.conf` cannot be written if `/system` is mounted read-only on
  the real system partition; `net.*` DNS properties still work.
- `external/curl` is not shipped, so `cacert.pem`/`CURL_CA_BUNDLE` are not
  included; OrangeFox's updater falls back to its BusyBox `wget` path.

## Credits

- OrangeFox Recovery Project and Team Win Recovery Project.
- WuXing90 begonia device/vendor trees and MediaTek WMT/WLAN blobs and
  firmware (SaiKrishna1504 as fallback device source).
- The OrangeFox `fox_16.0_wifidev` WLAN stack and the AOSP 16
  `wpa_supplicant_8` / `libnetutils` sources.
