# Linux 7.4 prebuilt kernel payload

This branch (`kernel-7.4`) replaces the old 4.14 prebuilt kernel with a
Linux 7.4 begonia payload. The vendor DTB and DTBO boot sections stay in
`prebuilt/dtb/mtk.dtb` and `prebuilt/dtbo.img`; the new 7.4 DTB is embedded
inside the kernel payload itself.

## What `prebuilt/Image.gz` contains

`prebuilt/Image.gz` is **not** a plain compressed ARM64 kernel. Its
decompressed contents are:

```text
bootstub (160 bytes)
ARM64 Linux 7.4 Image (loaded at 0x40200000 via image offset 0x180000)
product-tree begonia DTB (at offset 0x2e90000)
```

The MediaTek LK bootstub parses the vendor DTB/DTBO sections packed by
`mkbootimg`, merges the embedded product DTB (`mediatek,lk-fdt-merge`), and
patches the placeholder `linux,initrd-end` to LK's real ramdisk end.

| Item | Value |
| --- | --- |
| File | `prebuilt/Image.gz` |
| Compressed size | 18,085,146 bytes |
| Compressed SHA-256 | `fa93c84cc5ab9e1a6b9cbd41564501b370281ca2661225d8c8bef14ef752d62d` |
| Decompressed payload | 48,916,572 bytes |
| Bootstub | 160 bytes, SHA-256 `0dfb3ab89ebcc131bab60c991377e9a0f6a8b54ac5603d52eb9deaf3dafd197d` |
| Kernel banner | `Linux version 7.4.0-begonia+` (Debian clang 19.1.7 / LLD 19.1.7, built 2026-12-29 05:44 UTC) |
| Inner Image | offset `0x180000`, `text_offset=0`, `image_size=0x2d10000`, flags `0xa` |
| Product DTB | offset `0x2e90000`, 92,252 bytes, SHA-256 `4c18b656397a3498f07f583ad47abfdf31cdfe54ade73ecafc7cbaf970d2fe5d` |

Unchanged external boot sections:

| File | Size | SHA-256 |
| --- | ---: | --- |
| `prebuilt/dtb/mtk.dtb` | 165,214 bytes | `c96017c834b24b6c1824ed6eb36591bb0e7f1cffb4e666091d8dd5efab1857f3` |
| `prebuilt/dtbo.img` | 88,556 bytes | `ba9aa7b07e1a631813280b0ae6560f6cdda04ddc294719833e2cb837349ca0d3` |

## Provenance

- The user-provided Linux 7.4 build was delivered as `Image.gz`:
  18,057,186 bytes, SHA-256
  `68bfe87505332d15adeb4f052cb7e7501028d0286cdc359b3352418c844e4c5d`.
  Decompressed `Image`: 44,141,056 bytes, SHA-256
  `40aed47706be11d373c0fed1bad166d3c9618c8227333708ada653678208906f`.
  The user reported that this kernel works on Android; that is not a recovery
  hardware test for this project.
- Kernel source checkout: `Begonia-OSS-Dev/android_kernel_xiaomi_mt6785_7.4`
  at commit `6b0882c3558bc30196387e9d91e85fb6a8af2717` (shallow local
  checkout, kernel tree dated 2026-12-29 10:25 UTC). That repository is
  private and its GitHub Actions are blocked by a billing failure, so the
  kernel cannot be rebuilt in public CI.
- Bootstub compiled from `tools/begonia/bootstub.S`; the resulting 160-byte
  binary is identical to the stub used by the previous artifact.
- Product DTB built from the source tree with:

  ```sh
  make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=/tmp/work/dtb-build begonia_defconfig
  make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- O=/tmp/work/dtb-build \
      mediatek/mt6785-xiaomi-begonia-ms1-phone.dtb
  ```

  Source DTB: 91,619 bytes, SHA-256
  `b2214fc215b825cc2f80eac5583b727a8acd2aafb2b821e0adf440d33d582131`.
  Rebuilding with the uploaded `config.extracted` produced a byte-identical
  DTB. Packing added the `chosen` initrd placeholders and bootargs via
  `mkproduct.product_tree(dtb, 0x1000, panic=5)` and
  `mkramboot.stub_blob(..., wdt=30)`.
- Kernel config includes `CONFIG_MTK_LK_FDT_MERGE=y`,
  `CONFIG_MTK_LK_FDT_PHYS=0x4bc80000`, `CONFIG_RD_LZMA=y`,
  `CONFIG_RD_GZIP=y`, `CONFIG_EROFS_FS_ZIP=y`, and both Novatek panel
  firmware names (`nt36672a_begonia_csot.bin`, `nt36672a_begonia_tianma.bin`).

## Packing constants and bootargs

| Constant | Value |
| --- | --- |
| Load / bootstub base | `0x40080000` |
| Ramdisk address (`linux,initrd-start`) | `0x47c80000` |
| Tags base | `0x4bc80000` |
| Inner Image offset | `0x180000` |
| Product DTB offset | `align(0x180000 + 0x2d10000, 0x10000) = 0x2e90000` |
| Initrd placeholder end | `0x47c81000` (extended by `lk_fdt_merge`) |
| `panic=` | `5` |
| Watchdog | 30 s (`0xf008` encoded at bootstub offset 152) |

The embedded `chosen/bootargs` contains `rdinit=/init panic=5`,
`ramoops.mem_address=0x4d010000 ramoops.mem_size=0xa0000`,
`firmware_class.path=/vendor/firmware`,
`androidboot.boot_devices=bootdevice,11230000.mmc,11270000.ufshci`,
`androidboot.product.hardware.sku=begonia`, `androidboot.usbconfigfs=true`,
`androidboot.init_fatal_reboot_target=recovery`, and the vbmeta defaults. It
does not contain `loglevel=` or `ignore_loglevel`.

## Board configuration and ramdisk compression

`BoardConfig.mk` keeps boot image header v2, base `0x40078000`, ramdisk
offset `0x07c08000` (`0x47c80000`), tags offset `0x0bc08000` (`0x4bc80000`),
tags/DTB offset `0x0bc08000`, page size 2048, and the vendor DTB/DTBO flags:

```make
TARGET_PREBUILT_KERNEL := $(DEVICE_PATH)/prebuilt/Image.gz
BOARD_PREBUILT_DTBIMAGE_DIR := $(DEVICE_PATH)/prebuilt/dtb
BOARD_PREBUILT_DTBOIMAGE := $(DEVICE_PATH)/prebuilt/dtbo.img
BOARD_INCLUDE_RECOVERY_DTBO := true
BOARD_INCLUDE_DTB_IN_BOOTIMG := true
TARGET_KERNEL_VERSION := 7.4
```

`fox_begonia.mk` enables LZMA ramdisk compression:

```make
OF_USE_LZMA_COMPRESSION := 1
```

OrangeFox maps this to `BOARD_RAMDISK_USE_LZMA := true`, and the 7.4 kernel
has `CONFIG_RD_LZMA=y`. Size measurements on the prior ramdisk show why: a
117,811,968-byte cpio compresses to 49,653,250 bytes with gzip, but 34,006,322
bytes with LZMA preset 6 (30,876,625 at preset 9). The 18.1 MB 7.4 payload
plus an LZMA ramdisk fits the 64 MiB recovery image budget; the old gzip
ramdisk plus the larger kernel does not.

## Verification

`scripts/verify_prebuilt_kernel.py` runs in the GitHub Actions workflow before
any build starts. It verifies the compressed size/SHA-256, gzip round trip,
bootstub magic/offsets/watchdog word, ARM64 Image header and 7.4 banner,
required kernel strings, and the embedded product DTB (compatible, 8 CPUs,
`mediatek,lk-fdt-merge`, initrd placeholder range, bootargs). The old 4.14
`prebuilt/Image.gz` fails this check as expected.

## Hardware status

No physical begonia device was available for this work. Boot, display, touch,
USB/adb, WLAN, and FBE v1/v2 decryption are **not** hardware-verified for this
7.4 payload. Flash only to the `recovery` partition (never `boot`,
`vendor_boot`, or `super`) and record logs from a physical test.

If the payload is ever replaced, update `scripts/verify_prebuilt_kernel.py`,
this document, and the prebuilt hashes together.
