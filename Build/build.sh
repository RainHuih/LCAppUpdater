#!/bin/sh
# Build LCAppUpdater.dylib for iOS arm64. Requires Xcode and the iPhoneOS SDK.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOG="$(mktemp "${TMPDIR:-/tmp}/lc-build.XXXXXX.log")"
cleanup() {
  rc=$?
  rm -f "$LOG"
  if [ "$rc" -ne 0 ]; then
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
      echo "::error::build.sh failed (exit $rc)"
    else
      echo "error: build.sh failed (exit $rc)" >&2
    fi
  fi
  exit "$rc"
}
trap cleanup EXIT
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="${1:-$ROOT/dist/LCAppUpdater.dylib}"

if [ ! -d "$SDK" ]; then
  echo "error: iPhoneOS SDK not found. Install Xcode and try again." >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"

if ! xcrun clang -Wall -Wextra -Werror -fstack-protector-strong -D_FORTIFY_SOURCE=2 \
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
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  -framework UserNotifications \
  -framework Security \
  -lz \
  -lSystem \
  -install_name '@rpath/LCAppUpdater.dylib' \
  "$ROOT"/Sources/*.m \
  -o "$OUT" 2>"$LOG"; then
  cat "$LOG" >&2
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    grep -m 20 -E "error:|Undefined|undefined" "$LOG" | sed 's/^/::error::/' || true
  fi
  exit 1
fi

# Surface -Wall -Wextra warnings instead of swallowing them.
if [ -s "$LOG" ]; then
  cat "$LOG" >&2
fi

# D12: checksum sidecar next to the dylib.
if command -v shasum >/dev/null 2>&1; then
  (cd "$(dirname "$OUT")" && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256")
fi
echo "Built $OUT"
file "$OUT"
xcrun lipo -info "$OUT"
xcrun otool -L "$OUT"
