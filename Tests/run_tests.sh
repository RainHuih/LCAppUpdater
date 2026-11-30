#!/bin/sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/lcappupdater-macho-tests"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterMachO.m" \
  "$ROOT/Tests/LCUpdaterMachOTests.m" \
  -o "$OUT"

"$OUT"
