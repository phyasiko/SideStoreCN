#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [[ ! -d "$DEVELOPER_DIR" ]]; then
  echo "BLOCKED: Full Xcode is missing at $DEVELOPER_DIR." >&2
  exit 2
fi

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
NAME="SideStoreCN"
BUILD_DIR="$PROJECT_DIR/build"
OUT_DYLIB="$BUILD_DIR/${NAME}.dylib"
DIST_DIR="$PROJECT_DIR/dist"
DIST_DYLIB="$DIST_DIR/${NAME}.dylib"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$DIST_DIR"

echo "[1/3] Compiling Objective-C++, SwiftUI bridge, and litehook..."
xcrun -sdk iphoneos clang++ \
  -arch arm64 \
  -isysroot "$SDK_PATH" \
  -miphoneos-version-min=15.0 \
  -std=c++17 \
  -fobjc-arc \
  -fblocks \
  -O2 \
  -Wall \
  -Wno-unused-parameter \
  -Wno-deprecated-declarations \
  -c Sources/SideStoreCN.mm \
  -o "$BUILD_DIR/SideStoreCN.o"

xcrun -sdk iphoneos clang \
  -arch arm64 \
  -isysroot "$SDK_PATH" \
  -miphoneos-version-min=15.0 \
  -fobjc-arc \
  -fblocks \
  -O2 \
  -Wall \
  -Wno-unused-parameter \
  -I third_party/litehook/src \
  -c Sources/SwiftUIImports.m \
  -o "$BUILD_DIR/SwiftUIImports.o"

xcrun -sdk iphoneos clang \
  -arch arm64 \
  -isysroot "$SDK_PATH" \
  -miphoneos-version-min=15.0 \
  -fblocks \
  -fvisibility=hidden \
  -I third_party/litehook/external/include \
  -c third_party/litehook/src/litehook.c \
  -o "$BUILD_DIR/STLitehook.o"

xcrun --sdk iphoneos swiftc \
  -target arm64-apple-ios15.0 \
  -sdk "$SDK_PATH" \
  -O \
  -parse-as-library \
  -import-objc-header Sources/SCNSwiftUIBridge.h \
  -emit-object Sources/SwiftUITextBridge.swift \
  -o "$BUILD_DIR/SwiftUITextBridge.o"

echo "[2/3] Linking ${NAME}.dylib with embedded zh-Hans.min.json..."
xcrun --sdk iphoneos swiftc \
  -target arm64-apple-ios15.0 \
  -sdk "$SDK_PATH" \
  -emit-library \
  -Xlinker -install_name -Xlinker "@rpath/${NAME}.dylib" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __scn_json -Xlinker "Resources/zh-Hans.min.json" \
  -Xlinker -lc++ \
  -framework Foundation \
  -framework UIKit \
  -framework CoreFoundation \
  -framework SwiftUI \
  "$BUILD_DIR/SideStoreCN.o" \
  "$BUILD_DIR/SwiftUIImports.o" \
  "$BUILD_DIR/STLitehook.o" \
  "$BUILD_DIR/SwiftUITextBridge.o" \
  -o "$OUT_DYLIB"

echo "[3/3] Signing and verifying..."
codesign --force --sign "-" --timestamp=none "$OUT_DYLIB"
codesign --verify --strict --verbose=2 "$OUT_DYLIB"
file "$OUT_DYLIB"
xcrun lipo -archs "$OUT_DYLIB"

python3 - "$OUT_DYLIB" Resources/zh-Hans.min.json <<'PY'
import json, os, struct, sys

dylib, json_path = sys.argv[1], sys.argv[2]
expected_bytes = os.path.getsize(json_path)
expected_entries = len(json.load(open(json_path, encoding="utf-8"))["translations"])
data = open(dylib, "rb").read()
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
PY

SYMS="$(nm -gU "$OUT_DYLIB")"
printf '%s\n' "$SYMS" | grep -q "_SCNTranslateSwiftUIText"
if printf '%s\n' "$SYMS" | grep -q "_SCNSwiftFontSystem\|_SCNNotifySwiftUIFontBridge"; then
  echo "Unexpected font-bridge symbol in $OUT_DYLIB" >&2
  exit 1
fi

cp "$OUT_DYLIB" "$DIST_DYLIB"
(
  cd "$DIST_DIR"
  shasum -a 256 "${NAME}.dylib" | tee SHA256SUMS.txt
)
echo "BUILT $DIST_DYLIB"
