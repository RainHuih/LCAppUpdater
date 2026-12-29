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
# Function, not a word-split string (route-E r2 m6): paths
# with spaces must survive every step below.
if command -v shasum >/dev/null 2>&1; then
  sha256_file() { shasum -a 256 "$1"; }
elif command -v sha256sum >/dev/null 2>&1; then
  sha256_file() { sha256sum "$1"; }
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
  USE_CCACHE=1
else
  USE_CCACHE=0
fi
# Log channel floor (compile-time, LCUpdaterLog.h):
# dev = DEBUG (all), beta = INFO, release = WARN.
# Explicit LC_LOG_CHANNEL wins (local size checks);
# otherwise derive from the Actions ref so no workflow
# edit is needed: feat branch = dev, prerelease tag =
# beta, stable tag = release, anything else = dev.
# The -D rides every compile line, so ccache keys differ
# per channel and objects never mix across floors.
case "${LC_LOG_CHANNEL:-}" in
  dev) LC_LOG_MIN_LEVEL=0 ;;
  beta) LC_LOG_MIN_LEVEL=1 ;;
  release) LC_LOG_MIN_LEVEL=2 ;;
  '')
    case "${GITHUB_REF:-}" in
      refs/tags/*beta*|refs/tags/*alpha*|refs/tags/*nightly*|refs/tags/*-rc*|refs/tags/*+rc*|refs/tags/*-dev*|refs/tags/*+dev*|refs/tags/*-pre*|refs/tags/*+pre*)
        LC_LOG_MIN_LEVEL=1 ;;
      refs/tags/*)
        LC_LOG_MIN_LEVEL=2 ;;
      *)
        LC_LOG_MIN_LEVEL=0 ;;
    esac ;;
  *)
    echo "error: LC_LOG_CHANNEL must be dev, beta or release" >&2
    exit 1 ;;
esac
echo "Log floor: LC_LOG_MIN_LEVEL=$LC_LOG_MIN_LEVEL"
export SDK CLANG USE_CCACHE WORK ROOT LC_LOG_MIN_LEVEL
# Compile flags live literally in the xargs worker below
# (exactly the compile-relevant subset of the old single
# clang invocation; link-only flags move to the link
# step). No $CC/$CFLAGS word splitting: an SDK, TMPDIR or
# repo path containing spaces used to shatter them
# (route-E r2 m6).

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
case "$JOBS" in ''|*[!0-9]*) JOBS=4 ;; esac
[ "$JOBS" -ge 1 ] || JOBS=4

# Sorted source list: object/link order is deterministic.
# Basenames only (repo-controlled, no spaces): the worker
# re-joins $ROOT/Sources, so a spaced repo path never
# passes through xargs word splitting. Shell glob order
# is sorted.
: > "$WORK/sources.txt"
for src in "$ROOT"/Sources/*.m; do
  basename "$src" >> "$WORK/sources.txt"
done
# Vendored md4c parser (MIT, Sources/Vendor/md4c).
echo "Vendor/md4c/md4c.c" >> "$WORK/sources.txt"
echo "Compiling $(wc -l < "$WORK/sources.txt" | tr -d ' ') files, $JOBS jobs, ccache=$USE_CCACHE"
START="$(date +%s)"
# xargs exits non-zero if any compile fails; per-file logs are
# printed below so the failing file/error is readable.
set +e
xargs -P "$JOBS" -I SRC sh -c '
  base="$(basename "$1")"
  base="${base%.*}"
  src="$ROOT/Sources/$1"
  case "$1" in
    *.c) lang="-std=c99" ;;
    *) lang="-fobjc-arc" ;;
  esac
  if [ "$USE_CCACHE" -eq 1 ]; then
    ccache "$CLANG" -Wall -Wextra -Werror -fstack-protector-strong \
      -D_FORTIFY_SOURCE=2 -arch arm64 -isysroot "$SDK" \
      -miphoneos-version-min=15.0 $lang -Oz -flto=full \
      -fvisibility=hidden -DLC_LOG_MIN_LEVEL="$LC_LOG_MIN_LEVEL" \
      -c "$src" -o "$WORK/obj/$base.o" 2>"$WORK/log/$base.log"
  else
    "$CLANG" -Wall -Wextra -Werror -fstack-protector-strong \
      -D_FORTIFY_SOURCE=2 -arch arm64 -isysroot "$SDK" \
      -miphoneos-version-min=15.0 $lang -Oz -flto=full \
      -fvisibility=hidden -DLC_LOG_MIN_LEVEL="$LC_LOG_MIN_LEVEL" \
      -c "$src" -o "$WORK/obj/$base.o" 2>"$WORK/log/$base.log"
  fi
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

# Link in sorted-source order with the old link flags
# verbatim. Objects ride positional parameters, never a
# word-split string (r2 m6).
set --
while IFS= read -r name; do
  base="$(basename "$name")"
  set -- "$@" "$WORK/obj/${base%.*}.o"
done < "$WORK/sources.txt"
START="$(date +%s)"
if ! "$CLANG" -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=15.0 \
  -Oz -flto=full -mllvm -enable-machine-outliner=always \
  -Wl,-dead_strip -Wl,-no_exported_symbols \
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
  "$@" \
  -o "$OUT" 2>"$WORK/link.log"; then
  cat "$WORK/link.log" >&2
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    grep -m 20 -E "error:|Undefined|undefined" "$WORK/link.log" | sed 's/^/::error::/' || true
  fi
  exit 1
fi
[ -s "$WORK/link.log" ] && cat "$WORK/link.log" >&2
echo "Link step: $(( $(date +%s) - START ))s"

# Size (2026-12-28 audit): strip local symbols before
# the sidecar, so the shipped dylib, its sha256 and
# the self-update staged bytes are all the stripped
# form. Exported symbols stay (-x). Provenance compares
# staged vs signed outside signing-owned fields, so a
# smaller LINKEDIT is not a mismatch.
xcrun strip -x "$OUT"
echo "Stripped $OUT: $(wc -c < "$OUT" | tr -d ' ') bytes"

# D12: checksum sidecar next to the dylib. Mandatory:
# a missing/empty sidecar fails the build (E-m9).
(cd "$(dirname "$OUT")" && sha256_file "$(basename "$OUT")" > "$(basename "$OUT").sha256")
if [ ! -s "$OUT.sha256" ]; then
  echo "error: checksum sidecar missing or empty: $OUT.sha256" >&2
  exit 1
fi
echo "Sidecar $OUT.sha256"
echo "Built $OUT"
file "$OUT"
xcrun lipo -info "$OUT"
xcrun otool -L "$OUT"
