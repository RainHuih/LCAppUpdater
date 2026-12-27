#!/bin/sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CURRENT="startup"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/lcappupdater-tests.XXXXXX")"
cleanup() {
  rc=$?
  rm -rf "$TMP"
  if [ "$rc" -ne 0 ]; then
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
      echo "::error::run_tests failed at: $CURRENT (exit $rc)"
    else
      echo "error: run_tests failed at: $CURRENT (exit $rc)" >&2
    fi
  fi
  exit "$rc"
}
trap cleanup EXIT

# run_test <name> <extra clang flags or ""> <source/test files relative to repo...>
run_test() {
  CURRENT="$1"; flags="$2"; shift 2
  out="$TMP/$CURRENT"
  # Prefix each file with $ROOT via positional rotation (paths may contain spaces).
  count=$#
  while [ "$count" -gt 0 ]; do set -- "$@" "$ROOT/$1"; shift; count=$((count - 1)); done
  # D10: no unquoted $flags expansion; whitelist known flag sets.
  case "$flags" in
    "") set -- -framework Foundation "$@" ;;
    "-framework CoreGraphics") set -- -framework Foundation -framework CoreGraphics "$@" ;;
    "-framework Security") set -- -framework Foundation -framework Security "$@" ;;
    "-lz") set -- -framework Foundation -lz "$@" ;;
    *) echo "unknown test flags: $flags" >&2; exit 1 ;;
  esac
  # Capture output so a CI failure annotation carries the actual
  # compiler error / FAIL line, not only the test name (job logs
  # are not always reachable when triaging a red run).
  log="$TMP/$CURRENT.log"
  if ! xcrun clang -Wall -Wextra -Werror -fobjc-arc -I "$ROOT/Sources" "$@" -o "$out" >"$log" 2>&1; then
    cat "$log"
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
      grep -m 3 -E "error:|warning:" "$log" | while IFS= read -r line; do
        echo "::error::$CURRENT compile: $line"
      done
    fi
    return 1
  fi
  cat "$log"
  CURRENT="$CURRENT run"
  if ! "$out" >"$log" 2>&1; then
    cat "$log"
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
      grep -m 3 -E "^FAIL:" "$log" | while IFS= read -r line; do
        echo "::error::$CURRENT: $line"
      done
    fi
    return 1
  fi
  cat "$log"
}

# D11: policy tests must stay Foundation-only (no UIKit imports).
if grep -lE "#import <UIKit|@import UIKit" "$ROOT"/Tests/*.m >/dev/null 2>&1; then
  echo "UIKit import in host tests" >&2; exit 1
fi
run_test LCUpdaterDeb "-lz" Sources/LCUpdaterDeb.m Sources/LCUpdaterLocalization.m Tests/LCUpdaterDebTests.m
run_test LCUpdaterMachO "" Sources/LCUpdaterMachO.m Tests/LCUpdaterMachOTests.m
run_test LCUpdaterReleaseSelection "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterReleaseSelection.m Tests/LCUpdaterReleaseSelectionTests.m
run_test LCUpdaterArchivePolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterArchivePolicy.m Tests/LCUpdaterArchivePolicyTests.m
run_test LCUpdaterDisplayPolicy "" Sources/LCUpdaterDisplayPolicy.m Tests/LCUpdaterDisplayPolicyTests.m
run_test LCUpdaterTweakState "" Sources/LCUpdaterTweakState.m Tests/LCUpdaterTweakStateTests.m
run_test LCUpdaterBrowsePolicy "" Sources/LCUpdaterBrowsePolicy.m Tests/LCUpdaterBrowsePolicyTests.m
run_test LCUpdaterDownloadURLPolicy "" Sources/LCUpdaterDownloadURLPolicy.m Tests/LCUpdaterDownloadURLPolicyTests.m
run_test LCUpdaterArchiveProvenance "" Sources/LCUpdaterDownloadURLPolicy.m Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterArchivePolicy.m Sources/LCUpdaterArchiveProvenance.m Sources/LCUpdaterArchiveStore.m Sources/LCUpdaterFileHashPolicy.m Tests/LCUpdaterArchiveProvenanceTests.m
run_test LCUpdaterTargetPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterDownloadURLPolicy.m Sources/LCUpdaterArchivePolicy.m Sources/LCUpdaterArchiveProvenance.m Sources/LCUpdaterReleaseAliasPolicy.m Sources/LCUpdaterTargetPolicy.m Tests/LCUpdaterTargetPolicyTests.m
run_test LCUpdaterReleaseAliasPolicy "" Sources/LCUpdaterReleaseAliasPolicy.m Tests/LCUpdaterReleaseAliasPolicyTests.m
run_test LCUpdaterPresentationPolicy "" Sources/LCUpdaterPresentationPolicy.m Tests/LCUpdaterPresentationPolicyTests.m
run_test LCUpdaterHostAppsPolicy "" Sources/LCUpdaterHostAppsPolicy.m Tests/LCUpdaterHostAppsPolicyTests.m
run_test LCUpdaterDevWhitelistPolicy "" Sources/LCUpdaterDevWhitelistPolicy.m Tests/LCUpdaterDevWhitelistPolicyTests.m
run_test LCUpdaterBadgePolicy "" Sources/LCUpdaterBadgePolicy.m Tests/LCUpdaterBadgePolicyTests.m
run_test LCUpdaterTweakMovePolicy "" Sources/LCUpdaterTweakMovePolicy.m Tests/LCUpdaterTweakMovePolicyTests.m
run_test LCUpdaterTabCapsulePolicy "" Sources/LCUpdaterTabCapsulePolicy.m Tests/LCUpdaterTabCapsulePolicyTests.m
run_test LCUpdaterHitPolicy "-framework CoreGraphics" Sources/LCUpdaterHitPolicy.m Tests/LCUpdaterHitPolicyTests.m
run_test LCUpdaterCollapsePolicy "-framework CoreGraphics" Sources/LCUpdaterCollapsePolicy.m Tests/LCUpdaterCollapsePolicyTests.m
run_test LCUpdaterBatchPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterBatchPolicy.m Tests/LCUpdaterBatchPolicyTests.m
run_test LCUpdaterSourceDecode "" Sources/LCUpdaterSourceDecode.m Sources/LCUpdaterBundledKeystream.m Sources/LCUpdaterLocalization.m Tests/LCUpdaterSourceDecodeTests.m
run_test LCUpdaterAutoCheckPolicy "" Sources/LCUpdaterAutoCheckPolicy.m Tests/LCUpdaterAutoCheckPolicyTests.m
run_test LCUpdaterGitHubSearchPolicy "" Sources/LCUpdaterGitHubSearchPolicy.m Tests/LCUpdaterGitHubSearchPolicyTests.m
run_test LCUpdaterTranslation "-framework Security" Sources/LCUpdaterTranslation.m Sources/LCUpdaterLocalization.m Tests/LCUpdaterLogStub.m Tests/LCUpdaterTranslationTests.m
run_test LCUpdaterUnlockPolicy "" Sources/LCUpdaterUnlockPolicy.m Tests/LCUpdaterUnlockPolicyTests.m
run_test LCUpdaterSpeedIPAInfo "-lz" Sources/LCUpdaterDownloadSpeedPolicy.m Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterIPAInfo.m Tests/LCUpdaterSpeedIPAInfoTests.m
run_test LCUpdaterRepoImportPolicy "" Sources/LCUpdaterRepoImportPolicy.m Tests/LCUpdaterRepoImportPolicyTests.m
run_test LCUpdaterLocalization "" Sources/LCUpdaterLocalization.m Tests/LCUpdaterLocalizationTests.m
run_test LCUpdaterFallbackPolicy "" Sources/LCUpdaterFallbackPolicy.m Tests/LCUpdaterFallbackPolicyTests.m
run_test LCUpdaterRollbackPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterArchivePolicy.m Sources/LCUpdaterRollbackPolicy.m Tests/LCUpdaterRollbackPolicyTests.m
run_test LCUpdaterChangelogHighlightPolicy "" Sources/LCUpdaterChangelogHighlightPolicy.m Tests/LCUpdaterChangelogHighlightPolicyTests.m
run_test LCUpdaterDiagnosticsPolicy "" Sources/LCUpdaterDiagnosticsPolicy.m Tests/LCUpdaterDiagnosticsPolicyTests.m
run_test LCUpdaterStoragePolicy "" Sources/LCUpdaterStoragePolicy.m Tests/LCUpdaterStoragePolicyTests.m
run_test LCUpdaterFollowPolicy "" Sources/LCUpdaterFollowPolicy.m Sources/LCUpdaterVersionOrder.m Tests/LCUpdaterFollowPolicyTests.m
run_test LCUpdaterRingPolicy "-framework CoreGraphics" Sources/LCUpdaterRingPolicy.m Tests/LCUpdaterRingPolicyTests.m
run_test LCUpdaterRangeDownloadPolicy "" Sources/LCUpdaterRangeDownloadPolicy.m Tests/LCUpdaterRangeDownloadPolicyTests.m
run_test LCUpdaterBackgroundDownloadPolicy "" Sources/LCUpdaterBackgroundDownloadPolicy.m Tests/LCUpdaterBackgroundDownloadPolicyTests.m
run_test LCUpdaterTweakConflictPolicy "" Sources/LCUpdaterTweakConflictPolicy.m Tests/LCUpdaterTweakConflictPolicyTests.m
run_test LCUpdaterSwipeSwitchPolicy "" Sources/LCUpdaterSwipeSwitchPolicy.m Tests/LCUpdaterSwipeSwitchPolicyTests.m
run_test LCUpdaterLogPolicy "" Sources/LCUpdaterLogPolicy.m Tests/LCUpdaterLogPolicyTests.m
run_test LCUpdaterSafeValuePolicy "" Sources/LCUpdaterSafeValuePolicy.m Tests/LCUpdaterSafeValuePolicyTests.m
run_test LCUpdaterSelfUpdatePolicy "" Sources/LCUpdaterSafeValuePolicy.m Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterSelfUpdatePolicy.m Tests/LCUpdaterSelfUpdatePolicyTests.m
run_test LCUpdaterTokenPolicy "" Sources/LCUpdaterTokenPolicy.m Tests/LCUpdaterTokenPolicyTests.m
run_test LCUpdaterStorage "" Sources/LCUpdaterUserDefaultsStorage.m Tests/LCUpdaterStorageTests.m
run_test LCUpdaterFileHashPolicy "" Sources/LCUpdaterFileHashPolicy.m Tests/LCUpdaterFileHashPolicyTests.m
run_test LCUpdaterUIAddOnsPolicy "" Sources/LCUpdaterUIAddOnsPolicy.m Tests/LCUpdaterUIAddOnsPolicyTests.m
run_test LCUpdaterSync "" Sources/LCUpdaterSyncCrypto.m Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterBatchPolicy.m Sources/LCUpdaterSyncPayload.m Tests/LCUpdaterSyncTests.m
run_test LCUpdaterAppDownloads "" Tests/LCUpdaterAppDownloadsTests.m
run_test LCUpdaterTweaks "" Tests/LCUpdaterTweaksTests.m
run_test LCUpdaterNativeTab "" Tests/LCUpdaterNativeTabTests.m
