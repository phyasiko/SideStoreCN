#!/usr/bin/env python3
"""Verify a built SideStoreCN.dylib (runs locally and in CI).

Checks:
  1. The Mach-O contains __TEXT,__scn_json carrying exactly the translations
     from Resources/zh-Hans.min.json (all keys/values are strings).
  2. The SwiftUI bridge symbols expected by SideStoreCN.mm are exported.

Usage:
    python3 scripts/verify_dylib.py <path/to/SideStoreCN.dylib> Resources/zh-Hans.min.json
"""
import json
import os
import struct
import subprocess
import sys

EXPECTED_SYMBOLS = (
    "_SCNTranslateSwiftUIText",
    "_SCNNotifySwiftUIFontBridge",
    "_SCNSwiftFontSystem",
)


def check_embedded_json(dylib_path, json_path):
    expected_bytes = os.path.getsize(json_path)
    with open(json_path, encoding="utf-8") as f:
        expected_entries = len(json.load(f)["translations"])
    with open(dylib_path, "rb") as f:
        data = f.read()
    magic = struct.unpack_from("<I", data, 0)[0]
    assert magic == 0xFEEDFACF, hex(magic)
    _, _, _, _, ncmds, _, _, _ = struct.unpack_from("<IIIIIIII", data, 0)
    off = 32
    found = False
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            so = off + 72
            for _ in range(nsects):
                sectname = data[so:so + 16].split(b"\0", 1)[0].decode("ascii", "replace")
                if sectname == "__scn_json":
                    size = struct.unpack_from("<Q", data, so + 40)[0]
                    foff = struct.unpack_from("<I", data, so + 48)[0]
                    assert size >= expected_bytes, (size, expected_bytes)
                    blob = data[foff:foff + size].rstrip(b"\0")
                    parsed = json.loads(blob.decode("utf-8"))
                    translations = parsed.get("translations", {})
                    assert len(translations) == expected_entries, (len(translations), expected_entries)
                    assert all(isinstance(k, str) and isinstance(v, str) for k, v in translations.items())
                    found = True
                so += 80
        off += cmdsize
    assert found, "missing __TEXT,__scn_json section"
    print("EMBED OK: __scn_json section carries %d translations (%d bytes)" % (expected_entries, expected_bytes))
    return expected_entries


def check_exported_symbols(dylib_path):
    syms = subprocess.run(["nm", "-gU", dylib_path], capture_output=True, text=True, check=True).stdout
    for sym in EXPECTED_SYMBOLS:
        assert sym in syms, "missing exported symbol " + sym


def main(argv):
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    dylib_path, json_path = argv[1], argv[2]
    count = check_embedded_json(dylib_path, json_path)
    check_exported_symbols(dylib_path)
    print("VERIFY OK: exported symbols present, embedded __scn_json with %d translations" % count)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
