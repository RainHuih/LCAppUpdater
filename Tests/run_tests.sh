#!/bin/sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACHO_OUT="${TMPDIR:-/tmp}/lcappupdater-macho-tests"
RELEASE_OUT="${TMPDIR:-/tmp}/lcappupdater-release-tests"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterMachO.m" \
  "$ROOT/Tests/LCUpdaterMachOTests.m" \
  -o "$MACHO_OUT"

"$MACHO_OUT"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterReleaseSelection.m" \
  "$ROOT/Tests/LCUpdaterReleaseSelectionTests.m" \
  -o "$RELEASE_OUT"

"$RELEASE_OUT"
