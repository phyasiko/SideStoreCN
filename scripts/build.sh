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

python3 scripts/verify_dylib.py "$OUT_DYLIB" Resources/zh-Hans.min.json

cp "$OUT_DYLIB" "$DIST_DYLIB"
(
  cd "$DIST_DIR"
  shasum -a 256 "${NAME}.dylib" | tee SHA256SUMS.txt
)
echo "BUILT $DIST_DYLIB"
