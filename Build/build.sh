#!/bin/sh
# Build LCAppUpdater.dylib for iOS arm64. Requires Xcode and the iPhoneOS SDK.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="${1:-$ROOT/dist/LCAppUpdater.dylib}"

if [ ! -d "$SDK" ]; then
  echo "error: iPhoneOS SDK not found. Install Xcode and try again." >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"

# shellcheck disable=SC2046
xcrun clang \
  -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=15.0 \
  -fobjc-arc \
  -O2 \
  -dynamiclib \
  -framework Foundation \
  -framework UIKit \
  -framework QuartzCore \
  -framework CoreGraphics \
  -framework UniformTypeIdentifiers \
  -lz \
  -install_name '@rpath/LCAppUpdater.dylib' \
  "$ROOT"/Sources/*.m \
  -o "$OUT"

echo "Built $OUT"
file "$OUT"
xcrun lipo -info "$OUT"
xcrun otool -L "$OUT"
