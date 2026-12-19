#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Prepare Taito G-NET RO-055A PCMCIA G-Card and FC PCB Flash media archives from CHD."""

import argparse
import os
import subprocess
import tempfile
import zipfile


def dump_chd_tag(chd_path: str, tag: str) -> bytes:
    with tempfile.NamedTemporaryFile(delete=False) as tf:
        tmp_out = tf.name
    try:
        res = subprocess.run(
            ["chdman", "dumpmeta", "-i", chd_path, "-o", tmp_out, "-t", tag],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        if res.returncode != 0:
            return b""
        with open(tmp_out, "rb") as f:
            return f.read()
    finally:
        if os.path.exists(tmp_out):
            os.unlink(tmp_out)


def build_meta_block(idnt: bytes, cis: bytes, key: bytes, card_type: int = 1) -> bytes:
    meta = bytearray(1024)
    if idnt:
        meta[0x000 : 0x000 + min(512, len(idnt))] = idnt[:512]
    cis_pad = bytearray([0xFF] * 256)
    if cis:
        cis_pad[: min(256, len(cis))] = cis[:256]
    meta[0x200:0x300] = cis_pad
    if key:
        meta[0x300 : 0x300 + min(5, len(key))] = key[:5]
    meta[0x3F0] = card_type & 0xFF
    return bytes(meta)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--chd", required=True, help="Input RO-055A G-Card .chd file")
    ap.add_argument("--u30", required=True, help="Factory 2 MB flash.u30 Sub-BIOS image")
    ap.add_argument("--setname", default="raycris", help="Target setname (raycris or raycrisj)")
    ap.add_argument("--out-zip", required=True, help="Output gnet_<setname>.zip path")
    args = ap.parse_args()

    idnt = dump_chd_tag(args.chd, "IDNT")
    cis = dump_chd_tag(args.chd, "CIS ")
    key = dump_chd_tag(args.chd, "KEY ")
    meta = build_meta_block(idnt, cis, key, card_type=1)

    with open(args.u30, "rb") as f:
        u30_data = f.read()
    if len(u30_data) != 0x200000:
        raise ValueError(f"Expected 2 MB flash.u30, got {len(u30_data)} bytes")

    # Factory 10 MB FC NOR Flash layout: 2 MB U30 Sub-BIOS + 8 MB erased (0xFF)
    fc_flash = bytearray(b"\xFF" * 0xA00000)
    fc_flash[0:0x200000] = u30_data

    with tempfile.NamedTemporaryFile(delete=False, suffix=".img") as tf:
        raw_img = tf.name
    try:
        subprocess.run(
            ["chdman", "extractraw", "-i", args.chd, "-o", raw_img, "-f"],
            check=True,
        )
        with zipfile.ZipFile(args.out_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.write(raw_img, arcname=f"{args.setname}.img")
            zf.writestr(f"{args.setname}.meta", meta)
            zf.writestr(f"{args.setname}.flash", bytes(fc_flash))
    finally:
        if os.path.exists(raw_img):
            os.unlink(raw_img)


if __name__ == "__main__":
    main()
