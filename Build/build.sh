#!/bin/sh
# Build LCAppUpdater.dylib for iOS arm64. Requires Xcode and the iPhoneOS SDK.
# Per-file parallel compile (ccache-wrapped when available), then one link.
# Compile/link flags are identical to the previous single-invocation build;
# -arch arm64 is explicit, so an Intel host cross-compiles the same dylib.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/lc-build.XXXXXX")"
cleanup() {
  rc=$?
  rm -rf "$WORK"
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
# E-m9: the .sha256 sidecar is part of the deliverable
# (self-update verifies against it); fail before compiling
# when no checksum tool exists instead of silently
# shipping a dylib without one.
if command -v shasum >/dev/null 2>&1; then
  SHA256_CMD="shasum -a 256"
elif command -v sha256sum >/dev/null 2>&1; then
  SHA256_CMD="sha256sum"
else
  echo "error: neither shasum nor sha256sum found; cannot write the .sha256 sidecar" >&2
  exit 1
fi
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="${1:-$ROOT/dist/LCAppUpdater.dylib}"

if [ ! -d "$SDK" ]; then
  echo "error: iPhoneOS SDK not found. Install Xcode and try again." >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")" "$WORK/obj" "$WORK/log"

CLANG="$(xcrun -f clang)"
if command -v ccache >/dev/null 2>&1; then
  CC="ccache $CLANG"
else
  CC="$CLANG"
fi
export SDK CC WORK
# Compile flags: exactly the compile-relevant subset of the old
# single clang invocation (link-only flags move to the link step).
export CFLAGS="-Wall -Wextra -Werror -fstack-protector-strong -D_FORTIFY_SOURCE=2 -arch arm64 -isysroot $SDK -miphoneos-version-min=15.0 -fobjc-arc -O2"

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
case "$JOBS" in ''|*[!0-9]*) JOBS=4 ;; esac
[ "$JOBS" -ge 1 ] || JOBS=4

# Sorted source list: object/link order is deterministic.
ls "$ROOT"/Sources/*.m | sort > "$WORK/sources.txt"
echo "Compiling $(wc -l < "$WORK/sources.txt" | tr -d ' ') files, $JOBS jobs, CC=$CC"
START="$(date +%s)"
# xargs exits non-zero if any compile fails; per-file logs are
# printed below so the failing file/error is readable.
set +e
xargs -P "$JOBS" -I SRC sh -c '
  src="$1"
  base="$(basename "$src" .m)"
  # shellcheck disable=SC2086
  $CC $CFLAGS -c "$src" -o "$WORK/obj/$base.o" 2>"$WORK/log/$base.log"
' _ SRC < "$WORK/sources.txt"
COMPILE_RC=$?
set -e
echo "Compile step: $(( $(date +%s) - START ))s (exit $COMPILE_RC)"
# Surface warnings/errors instead of swallowing them.
for log in "$WORK"/log/*.log; do
  [ -s "$log" ] && cat "$log" >&2
done
if [ "$COMPILE_RC" -ne 0 ]; then
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    cat "$WORK"/log/*.log 2>/dev/null | grep -m 20 -E "error:" | sed 's/^/::error::/' || true
  fi
  exit 1
fi

# Link in sorted-source order with the old link flags verbatim.
OBJECTS=""
while IFS= read -r src; do
  OBJECTS="$OBJECTS $WORK/obj/$(basename "$src" .m).o"
done < "$WORK/sources.txt"
START="$(date +%s)"
# shellcheck disable=SC2086
if ! $CLANG -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=15.0 \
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
  $OBJECTS \
  -o "$OUT" 2>"$WORK/link.log"; then
  cat "$WORK/link.log" >&2
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    grep -m 20 -E "error:|Undefined|undefined" "$WORK/link.log" | sed 's/^/::error::/' || true
  fi
  exit 1
fi
[ -s "$WORK/link.log" ] && cat "$WORK/link.log" >&2
echo "Link step: $(( $(date +%s) - START ))s"

# D12: checksum sidecar next to the dylib. Mandatory:
# a missing/empty sidecar fails the build (E-m9).
# shellcheck disable=SC2086
(cd "$(dirname "$OUT")" && $SHA256_CMD "$(basename "$OUT")" > "$(basename "$OUT").sha256")
if [ ! -s "$OUT.sha256" ]; then
  echo "error: checksum sidecar missing or empty: $OUT.sha256" >&2
  exit 1
fi
echo "Sidecar $OUT.sha256"
echo "Built $OUT"
file "$OUT"
xcrun lipo -info "$OUT"
xcrun otool -L "$OUT"
