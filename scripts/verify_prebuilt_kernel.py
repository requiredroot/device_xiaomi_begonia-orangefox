#!/usr/bin/env python3
"""Statically verify the packed Linux 7.4 prebuilt kernel payload.

`prebuilt/Image.gz` is not a plain kernel image. It is:

    gzip(bootstub 160 bytes + Linux 7.4 arm64 Image + product-tree begonia DTB)

The MediaTek LK bootstub loads the inner kernel/DTB, lets lk_fdt_merge combine
the product DTB with the vendor DTB/DTBO sections packed by mkbootimg, and
extends the placeholder initrd-end to the real ramdisk end.  This script uses
only the Python standard library so the GitHub Actions runner can fail fast if
the committed payload is replaced, truncated or mispacked.
"""

from __future__ import annotations

import gzip
import hashlib
import re
import struct
import sys
from pathlib import Path

EXPECTED_SIZE = 18_085_146
EXPECTED_SHA256 = "fa93c84cc5ab9e1a6b9cbd41564501b370281ca2661225d8c8bef14ef752d62d"

KERNEL_ADDR = 0x40080000
RAMDISK_ADDR = 0x47C80000
TAGS_ADDR = 0x4BC80000

STUB_SIZE = 160
STUB_MAGIC = 0x10000005
IMAGE_OFF = 0x180000
IMAGE_SIZE = 0x2D10000
IMAGE_MAGIC = 0x644D5241  # "ARMd" (Linux arm64 Image header magic)
DTB_OFF = 0x2E90000
WATCHDOG_SECONDS = 30
WATCHDOG_ENCODED = ((WATCHDOG_SECONDS << 6) << 5) | 0x8
INITRD_PLACEHOLDER_START = 0x47C80000
INITRD_PLACEHOLDER_END = 0x47C81000

FDT_MAGIC = 0xD00DFEED


def fail(message: str) -> None:
    raise SystemExit(f"verify_prebuilt_kernel: FAIL: {message}")


def require(condition: bool, message: str) -> None:
    if not condition:
        fail(message)


def parse_fdt(blob: bytes) -> dict[str, dict[str, bytes]]:
    """Parse an FDT blob into {path: {property: raw_value}} using stdlib only."""
    require(len(blob) >= 40, "DTB is shorter than its 40-byte header")
    magic, total, off_struct, off_strings, off_rsv, version, _, cpu, str_size, struct_size = (
        struct.unpack_from(">10I", blob, 0)
    )
    require(magic == FDT_MAGIC, f"DTB magic is {magic:#x}, expected {FDT_MAGIC:#x}")
    require(total == len(blob), f"DTB totalsize {total} != slice length {len(blob)}")
    require(off_strings + str_size <= len(blob), "DTB strings block out of bounds")
    require(off_struct + struct_size <= len(blob), "DTB struct block out of bounds")
    require(version >= 16, f"unsupported DTB version {version}")

    strings = blob[off_strings : off_strings + str_size]
    nodes: dict[str, dict[str, bytes]] = {}
    stack: list[str] = []
    pos = off_struct

    while True:
        require(pos + 4 <= len(blob), "truncated DTB struct token")
        token = struct.unpack_from(">I", blob, pos)[0]
        pos += 4

        if token == 1:  # FDT_BEGIN_NODE
            end = blob.find(b"\0", pos)
            require(end != -1, "unterminated DTB node name")
            name = blob[pos:end].decode("ascii")
            pos = (end + 4) & ~3
            stack.append(name)
            parts = [part for part in stack if part]
            path = "/" + "/".join(parts) if parts else "/"
            nodes.setdefault(path, {})
        elif token == 2:  # FDT_END_NODE
            require(stack, "DTB END_NODE without matching BEGIN_NODE")
            stack.pop()
        elif token == 3:  # FDT_PROP
            require(pos + 8 <= len(blob), "truncated DTB property header")
            length, nameoff = struct.unpack_from(">II", blob, pos)
            pos += 8
            require(nameoff < len(strings), "DTB property name offset out of bounds")
            name_end = strings.find(b"\0", nameoff)
            require(name_end != -1, "unterminated DTB property name")
            key = strings[nameoff:name_end].decode("ascii")
            require(pos + length <= len(blob), "truncated DTB property value")
            parts = [part for part in stack if part]
            path = "/" + "/".join(parts) if parts else "/"
            nodes[path][key] = bytes(blob[pos : pos + length])
            pos = (pos + length + 3) & ~3
        elif token == 4:  # FDT_NOP
            continue
        elif token == 9:  # FDT_END
            break
        else:
            fail(f"unexpected DTB token {token:#x} at offset {pos - 4:#x}")

    require(stack == [], "DTB ended with unclosed nodes")
    return nodes


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} <prebuilt/Image.gz>")
    path = Path(sys.argv[1])
    require(path.is_file(), f"{path} does not exist")

    compressed = path.read_bytes()
    digest = hashlib.sha256(compressed).hexdigest()
    require(
        len(compressed) == EXPECTED_SIZE,
        f"compressed size {len(compressed)} != expected {EXPECTED_SIZE}",
    )
    require(
        digest == EXPECTED_SHA256,
        f"sha256 {digest} != expected {EXPECTED_SHA256}",
    )

    try:
        payload = gzip.decompress(compressed)
    except Exception as exc:  # noqa: BLE001 - report any gzip failure clearly
        fail(f"payload is not valid gzip: {exc}")

    require(len(payload) >= STUB_SIZE, "payload too small for bootstub")
    require(len(payload) + KERNEL_ADDR <= RAMDISK_ADDR, "payload overlaps RAMDISK_ADDR")
    require(len(payload) + KERNEL_ADDR <= TAGS_ADDR, "payload overlaps TAGS_ADDR")

    # Bootstub relocation offsets and watchdog word.
    stub = payload[:STUB_SIZE]
    require(
        struct.unpack_from("<I", stub, 0)[0] == STUB_MAGIC,
        "bootstub magic mismatch",
    )
    for marker, offset, expected in (
        (b"ESFFOBTD", 136, DTB_OFF),
        (b"ESFFOIMG", 144, IMAGE_OFF),
        (b"EXWDTLEN", 152, WATCHDOG_ENCODED),
    ):
        require(stub.count(marker) == 0, f"bootstub still contains {marker!r}")
        got = struct.unpack_from("<Q", stub, offset)[0]
        require(got == expected, f"bootstub {marker!r} word {got:#x} != {expected:#x}")

    # Inner arm64 Linux Image header and version strings.
    require(len(payload) >= IMAGE_OFF + 0x40, "payload truncated before Image header")
    text_offset, image_size, flags = struct.unpack_from(
        "<QQQ", payload, IMAGE_OFF + 8
    )
    magic = struct.unpack_from("<I", payload, IMAGE_OFF + 0x38)[0]
    require(magic == IMAGE_MAGIC, f"arm64 Image magic {magic:#x} mismatch")
    require(text_offset == 0, f"text_offset {text_offset:#x} != 0")
    require(image_size == IMAGE_SIZE, f"image_size {image_size:#x} != {IMAGE_SIZE:#x}")
    require(IMAGE_OFF + image_size <= DTB_OFF, "Image overlaps product DTB")

    image = payload[IMAGE_OFF:DTB_OFF]
    banner_match = re.search(rb"Linux version [^\x00\n]{0,120}", image)
    require(banner_match is not None, "Linux version banner not found in Image")
    banner = banner_match.group(0).decode("ascii", errors="replace")
    require(banner.startswith("Linux version 7.4.0-begonia+"), f"unexpected banner: {banner}")
    require(b"Linux version 4.14" not in image, "old 4.14 kernel banner still present")
    for required in (
        b"lk_fdt_merge",
        b"nt36672a_begonia_csot.bin",
        b"nt36672a_begonia_tianma.bin",
    ):
        require(required in image, f"expected kernel string missing: {required!r}")

    # Embedded product-tree begonia DTB (last section of the payload).
    require(DTB_OFF < len(payload), "payload truncated before product DTB")
    dtb = payload[DTB_OFF:]
    nodes = parse_fdt(dtb)

    require("/" in nodes, "DTB root node missing")
    compatible = nodes["/"]["compatible"]
    require(b"xiaomi,begonia" in compatible, "DTB compatible lacks xiaomi,begonia")
    require(b"mediatek,mt6785" in compatible, "DTB compatible lacks mediatek,mt6785")
    require("/memory@40000000" in nodes, "DTB /memory@40000000 node missing")
    cpus = [p for p in nodes if p.startswith("/cpus/cpu@")]
    require(len(cpus) == 8, f"DTB has {len(cpus)} CPU nodes, expected 8")

    chosen = nodes.get("/chosen", {})
    require("mediatek,lk-fdt-merge" in chosen, "DTB lacks /chosen/mediatek,lk-fdt-merge")
    require("linux,initrd-start" in chosen, "DTB lacks linux,initrd-start")
    require("linux,initrd-end" in chosen, "DTB lacks linux,initrd-end")
    initrd_start = struct.unpack(">Q", chosen["linux,initrd-start"])[0]
    initrd_end = struct.unpack(">Q", chosen["linux,initrd-end"])[0]
    require(
        initrd_start == INITRD_PLACEHOLDER_START,
        f"initrd-start {initrd_start:#x} != {INITRD_PLACEHOLDER_START:#x}",
    )
    require(
        initrd_end == INITRD_PLACEHOLDER_END,
        f"initrd-end {initrd_end:#x} != {INITRD_PLACEHOLDER_END:#x}",
    )
    require(
        initrd_start == RAMDISK_ADDR,
        f"initrd-start {initrd_start:#x} does not match BOARD RAMDISK address",
    )

    bootargs = chosen.get("bootargs", b"").rstrip(b"\0").decode("ascii", errors="replace")
    tokens = set(bootargs.split())
    for token in (
        "rdinit=/init",
        "panic=5",
        "ramoops.mem_address=0x4d010000",
        "ramoops.mem_size=0xa0000",
        "firmware_class.path=/vendor/firmware",
        "androidboot.boot_devices=bootdevice,11230000.mmc,11270000.ufshci",
        "androidboot.product.hardware.sku=begonia",
        "androidboot.usbconfigfs=true",
        "androidboot.init_fatal_reboot_target=recovery",
        "androidboot.vbmeta.avb_version=1.1",
    ):
        require(token in tokens, f"DTB bootargs missing {token!r}")
    require(
        not any(t.startswith("loglevel=") for t in tokens),
        "DTB bootargs still contain loglevel=",
    )
    require("ignore_loglevel" not in tokens, "DTB bootargs still contain ignore_loglevel")

    print(f"Verified {path}: {len(compressed)} bytes, sha256 {digest}")
    print(f"  payload: {len(payload)} bytes (bootstub {STUB_SIZE} bytes)")
    print(f"  {banner}")
    print(
        f"  Image: offset {IMAGE_OFF:#x}, text_offset {text_offset:#x}, "
        f"image_size {image_size:#x}, flags {flags:#x}"
    )
    print(
        f"  product DTB: offset {DTB_OFF:#x}, {len(dtb)} bytes, "
        f"initrd placeholder {initrd_start:#x}..{initrd_end:#x}, cpus {len(cpus)}"
    )
    print("  external vendor dtb/dtbo sections unchanged; LZMA ramdisk required")


if __name__ == "__main__":
    main()
