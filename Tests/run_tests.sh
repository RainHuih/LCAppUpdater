#!/bin/sh
# Host tests: compile + run each Tests/*.m against the
# Foundation-only sources it links. Tests run in parallel
# (LC_TEST_JOBS, default CPU count capped at 16), each with
# a compile timeout (LC_TEST_COMPILE_TIMEOUT, default 180s)
# and a run timeout (LC_TEST_TIMEOUT, default 60s) so one
# hung test names itself instead of eating the job timeout.
# Logs print in registration order after all tests finish;
# every test runs even when an earlier one fails.
#
# Sanitizers (route-E E-M3, r2 m5): LC_TEST_SANITIZE=
# big|all|0. Unset means big everywhere, local included,
# so a local green means the same thing as a CI green;
# =0 is the explicit fast opt-out. The big stateful
# suites (sync/translation/provenance/tweak-state/
# orchestration/Mach-O) build with ASan+UBSan, the rest
# stay plain for speed. =all sanitizes every test; =1 is
# an alias of big.
#
# Coverage (r2 m5): LC_TEST_COVERAGE=1 adds LLVM source
# coverage flags and prints an llvm-cov summary at the
# end. Report-only, no threshold gate: no baseline has
# been measured yet, and an invented gate would be noise.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/lcappupdater-tests.XXXXXX")"
cleanup() {
  rc=$?
  rm -rf "$TMP"
  exit "$rc"
}
trap cleanup EXIT

JOBS="${LC_TEST_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
case "$JOBS" in ''|*[!0-9]*) JOBS=4 ;; esac
[ "$JOBS" -ge 1 ] || JOBS=1
[ "$JOBS" -le 16 ] || JOBS=16
RUN_TIMEOUT="${LC_TEST_TIMEOUT:-60}"
COMPILE_TIMEOUT="${LC_TEST_COMPILE_TIMEOUT:-180}"
case "$RUN_TIMEOUT" in ''|*[!0-9]*) RUN_TIMEOUT=60 ;; esac
case "$COMPILE_TIMEOUT" in ''|*[!0-9]*) COMPILE_TIMEOUT=180 ;; esac
SANITIZE="${LC_TEST_SANITIZE:-big}"
case "$SANITIZE" in
  0|big|all) ;;
  1) SANITIZE=big ;;
  *) echo "unknown LC_TEST_SANITIZE: $SANITIZE (want 0|big|all)" >&2; exit 1 ;;
esac
# Leak detection: explicit, not assumed (r2 m5). ASan's
# LeakSanitizer is unsupported on macOS, so detect_leaks=1
# there is at best ignored; declare 0 on Darwin, 1 elsewhere.
if [ "$(uname -s)" = "Darwin" ]; then
  export ASAN_OPTIONS="abort_on_error=1:detect_leaks=0"
else
  export ASAN_OPTIONS="abort_on_error=1:detect_leaks=1"
fi
COVERAGE="${LC_TEST_COVERAGE:-0}"
case "$COVERAGE" in
  0|1) ;;
  *) echo "unknown LC_TEST_COVERAGE: $COVERAGE (want 0|1)" >&2; exit 1 ;;
esac
export UBSAN_OPTIONS="print_stacktrace=1:halt_on_error=1"
BIG_TESTS=" LCUpdaterMarkdownPolicy LCUpdaterSync LCUpdaterTranslation LCUpdaterArchiveProvenance LCUpdaterTweakState LCUpdaterOrchestration LCUpdaterMachO "
echo "run_tests: jobs=$JOBS sanitize=$SANITIZE coverage=$COVERAGE run-timeout=${RUN_TIMEOUT}s compile-timeout=${COMPILE_TIMEOUT}s"

# run_with_timeout <seconds> <logfile> <command...>
# No GNU timeout on stock macOS: poll the child, TERM then
# KILL past the limit, report 124 like timeout(1).
run_with_timeout() {
  # Prefixed names: sh functions share globals, and the
  # caller keeps its own $log/$name across this call.
  rwt_limit="$1"; rwt_log="$2"; shift 2
  # Own process group (route-E r2 m6): TERM/KILL must reach
  # cc1 and any process the test forks, not only the direct
  # child, or orphans keep eating CPU and writing into the
  # deleted TMP. perl setsid+exec preserves the pid; stock
  # macOS has perl. Without it, fall back to direct kill.
  if command -v perl >/dev/null 2>&1; then
    perl -e 'use POSIX qw(setsid); setsid(); exec @ARGV' -- "$@" \
      >"$rwt_log" 2>&1 &
  else
    "$@" >"$rwt_log" 2>&1 &
  fi
  rwt_pid=$!
  rwt_waited=0
  rwt_limit_tenths=$((rwt_limit * 10))
  while kill -0 "$rwt_pid" 2>/dev/null; do
    if [ "$rwt_waited" -ge "$rwt_limit_tenths" ]; then
      echo "TIMEOUT after ${rwt_limit}s: $*" >>"$rwt_log"
      kill -TERM "-$rwt_pid" 2>/dev/null || kill -TERM "$rwt_pid" 2>/dev/null || true
      sleep 2
      kill -KILL "-$rwt_pid" 2>/dev/null || kill -KILL "$rwt_pid" 2>/dev/null || true
      wait "$rwt_pid" 2>/dev/null || true
      return 124
    fi
    sleep 0.1
    rwt_waited=$((rwt_waited + 1))
  done
  wait "$rwt_pid"
}

# run_one <name> <extra clang flags or ""> <files relative to repo...>
# Writes $TMP/<name>.log and $TMP/<name>.status (exit code).
run_one() {
  name="$1"; flags="$2"; shift 2
  out="$TMP/$name"
  log="$TMP/$name.log"
  : >"$log"
  # Prefix each file with $ROOT via positional rotation (paths may contain spaces).
  count=$#
  while [ "$count" -gt 0 ]; do set -- "$@" "$ROOT/$1"; shift; count=$((count - 1)); done
  # D10: no unquoted $flags expansion; whitelist known flag sets.
  case "$flags" in
    "") set -- -framework Foundation "$@" ;;
    "-framework CoreGraphics") set -- -framework Foundation -framework CoreGraphics "$@" ;;
    "-framework Security") set -- -framework Foundation -framework Security "$@" ;;
    "-lz") set -- -framework Foundation -lz "$@" ;;
    "-framework Security -lz") set -- -framework Foundation -framework Security -lz "$@" ;;
    *) echo "unknown test flags: $flags" >>"$log"; echo 1 >"$TMP/$name.status"; return ;;
  esac
  sanitized=0
  case "$SANITIZE" in
    all) sanitized=1 ;;
    big)
      case "$BIG_TESTS" in *" $name "*) sanitized=1 ;; esac
      ;;
  esac
  if [ "$sanitized" -eq 1 ]; then
    set -- -fsanitize=address,undefined -fno-sanitize-recover=all "$@"
    echo "== $name (ASan+UBSan)" >>"$log"
  else
    echo "== $name" >>"$log"
  fi
  if [ "$COVERAGE" -eq 1 ]; then
    set -- -fprofile-instr-generate -fcoverage-mapping "$@"
  fi
  # Capture output so a CI failure annotation carries the actual
  # compiler error / FAIL line, not only the test name (job logs
  # are not always reachable when triaging a red run).
  if ! run_with_timeout "$COMPILE_TIMEOUT" "$TMP/$name.compile.log" \
      xcrun clang -Wall -Wextra -Werror -fobjc-arc -I "$ROOT/Sources" "$@" -o "$out"; then
    cat "$TMP/$name.compile.log" >>"$log"
    echo 1 >"$TMP/$name.status"
    return
  fi
  cat "$TMP/$name.compile.log" >>"$log"
  if ! run_with_timeout "$RUN_TIMEOUT" "$TMP/$name.run.log" \
      env LLVM_PROFILE_FILE="$TMP/$name.profraw" "$out"; then
    cat "$TMP/$name.run.log" >>"$log"
    echo 1 >"$TMP/$name.status"
    return
  fi
  cat "$TMP/$name.run.log" >>"$log"
  echo 0 >"$TMP/$name.status"
}

NAMES=""
SPAWNED=0
# run_test <name> <flags> <files...>: spawn, throttled to JOBS.
# Completion is counted by status files, not pid liveness
# (reaped zombies make kill -0 lie in both directions).
run_test() {
  NAMES="$NAMES $1"
  while [ $((SPAWNED - $(ls "$TMP"/*.status 2>/dev/null | wc -l))) -ge "$JOBS" ]; do
    sleep 0.2
  done
  SPAWNED=$((SPAWNED + 1))
  # Status file must land even if run_one dies mid-way
  # (set -e), or the throttle above waits forever.
  ( run_one "$@" || true
    [ -f "$TMP/$1.status" ] || echo 1 >"$TMP/$1.status" ) &
}

finish_tests() {
  wait
  failed=""
  passed=0
  for name in $NAMES; do
    cat "$TMP/$name.log"
    if [ "$(cat "$TMP/$name.status" 2>/dev/null || echo 1)" = "0" ]; then
      passed=$((passed + 1))
    else
      failed="$failed $name"
      if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
        grep -m 3 -E "error:|warning:|^FAIL:|TIMEOUT|runtime error|AddressSanitizer" \
          "$TMP/$name.log" | while IFS= read -r line; do
          echo "::error::$name: $line"
        done || true
      fi
    fi
  done
  if [ "$COVERAGE" -eq 1 ]; then
    # Report-only summary (r2 m5): merge every profraw and
    # print llvm-cov totals. Best-effort — a coverage tool
    # failure must not mask the test verdict.
    if ls "$TMP"/*.profraw >/dev/null 2>&1 && \
       xcrun llvm-profdata merge -sparse "$TMP"/*.profraw \
         -o "$TMP/coverage.profdata" 2>/dev/null; then
      cov_objects=""
      for name in $NAMES; do
        [ -f "$TMP/$name" ] && cov_objects="$cov_objects -object $TMP/$name"
      done
      echo "run_tests: coverage summary (report-only, no gate)"
      # shellcheck disable=SC2086
      xcrun llvm-cov report $cov_objects \
        -instr-profile="$TMP/coverage.profdata" \
        -ignore-filename-regex='Tests/' 2>/dev/null | tail -5 || true
    else
      echo "run_tests: coverage requested but no profraw/toolchain summary available"
    fi
  fi
  echo "run_tests: $passed passed, failed:${failed:- none}"
  if [ -n "$failed" ]; then
    if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
      echo "::error::run_tests failed:$failed"
    else
      echo "error: run_tests failed:$failed" >&2
    fi
    exit 1
  fi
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
run_test LCUpdaterTweakState "" Sources/LCUpdaterTweakConflictPolicy.m Sources/LCUpdaterTweakState.m Tests/LCUpdaterTweakStateTests.m
run_test LCUpdaterBrowsePolicy "" Sources/LCUpdaterBrowsePolicy.m Tests/LCUpdaterBrowsePolicyTests.m
run_test LCUpdaterDownloadURLPolicy "" Sources/LCUpdaterDownloadURLPolicy.m Tests/LCUpdaterDownloadURLPolicyTests.m
run_test LCUpdaterArchiveProvenance "" Sources/LCUpdaterDownloadURLPolicy.m Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterArchivePolicy.m Sources/LCUpdaterArchiveProvenance.m Sources/LCUpdaterArchiveStore.m Sources/LCUpdaterFileHashPolicy.m Tests/LCUpdaterArchiveProvenanceTests.m
run_test LCUpdaterTargetPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterDownloadURLPolicy.m Sources/LCUpdaterArchivePolicy.m Sources/LCUpdaterArchiveProvenance.m Sources/LCUpdaterReleaseAliasPolicy.m Sources/LCUpdaterTargetPolicy.m Tests/LCUpdaterTargetPolicyTests.m
run_test LCUpdaterReleaseAliasPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterDownloadURLPolicy.m Sources/LCUpdaterReleaseAliasPolicy.m Tests/LCUpdaterReleaseAliasPolicyTests.m
run_test LCUpdaterPresentationPolicy "" Sources/LCUpdaterPresentationPolicy.m Tests/LCUpdaterPresentationPolicyTests.m
run_test LCUpdaterHostAppsPolicy "" Sources/LCUpdaterHostAppsPolicy.m Tests/LCUpdaterHostAppsPolicyTests.m
run_test LCUpdaterDevWhitelistPolicy "" Sources/LCUpdaterDevWhitelistPolicy.m Tests/LCUpdaterDevWhitelistPolicyTests.m
run_test LCUpdaterBadgePolicy "" Sources/LCUpdaterBadgePolicy.m Tests/LCUpdaterBadgePolicyTests.m
run_test LCUpdaterTweakMovePolicy "" Sources/LCUpdaterTweakMovePolicy.m Tests/LCUpdaterTweakMovePolicyTests.m
run_test LCUpdaterTabCapsulePolicy "" Sources/LCUpdaterTabCapsulePolicy.m Tests/LCUpdaterTabCapsulePolicyTests.m
run_test LCUpdaterHitPolicy "-framework CoreGraphics" Sources/LCUpdaterHitPolicy.m Tests/LCUpdaterHitPolicyTests.m
run_test LCUpdaterCollapsePolicy "-framework CoreGraphics" Sources/LCUpdaterCollapsePolicy.m Tests/LCUpdaterCollapsePolicyTests.m
run_test LCUpdaterBatchPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterBatchPolicy.m Tests/LCUpdaterBatchPolicyTests.m
run_test LCUpdaterSourceDecode "-lz" Sources/LCUpdaterSourceDecode.m Sources/LCUpdaterBundledKeystream.m Sources/LCUpdaterLocalization.m Tests/LCUpdaterSourceDecodeTests.m
run_test LCUpdaterAutoCheckPolicy "" Sources/LCUpdaterAutoCheckPolicy.m Tests/LCUpdaterAutoCheckPolicyTests.m
run_test LCUpdaterGitHubSearchPolicy "" Sources/LCUpdaterGitHubSearchPolicy.m Tests/LCUpdaterGitHubSearchPolicyTests.m
run_test LCUpdaterTranslation "-framework Security -lz" Sources/LCUpdaterTranslation.m Sources/LCUpdaterDiagnosticsPolicy.m Sources/LCUpdaterKeychain.m Sources/LCUpdaterLocalization.m Tests/LCUpdaterLogStub.m Tests/LCUpdaterTranslationTests.m
run_test LCUpdaterKeychain "-framework Security" Sources/LCUpdaterKeychain.m Tests/LCUpdaterKeychainTests.m
run_test LCUpdaterUnlockPolicy "" Sources/LCUpdaterUnlockPolicy.m Tests/LCUpdaterUnlockPolicyTests.m
run_test LCUpdaterSpeedIPAInfo "-lz" Sources/LCUpdaterDownloadSpeedPolicy.m Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterIPAInfo.m Tests/LCUpdaterSpeedIPAInfoTests.m
run_test LCUpdaterRepoImportPolicy "" Sources/LCUpdaterRepoImportPolicy.m Tests/LCUpdaterRepoImportPolicyTests.m
run_test LCUpdaterLocalization "-lz" Sources/LCUpdaterLocalization.m Tests/LCUpdaterLocalizationTests.m
run_test LCUpdaterFallbackPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterFallbackPolicy.m Tests/LCUpdaterFallbackPolicyTests.m
run_test LCUpdaterRollbackPolicy "" Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterArchivePolicy.m Sources/LCUpdaterRollbackPolicy.m Tests/LCUpdaterRollbackPolicyTests.m
run_test LCUpdaterChangelogHighlightPolicy "" Sources/LCUpdaterChangelogHighlightPolicy.m Tests/LCUpdaterChangelogHighlightPolicyTests.m
run_test LCUpdaterMarkdownPolicy "" Sources/LCUpdaterMarkdownPolicy.m Sources/Vendor/md4c/md4c.c Tests/LCUpdaterMarkdownPolicyTests.m
run_test LCUpdaterDiagnosticsPolicy "" Sources/LCUpdaterDiagnosticsPolicy.m Tests/LCUpdaterDiagnosticsPolicyTests.m
run_test LCUpdaterStoragePolicy "" Sources/LCUpdaterStoragePolicy.m Tests/LCUpdaterStoragePolicyTests.m
run_test LCUpdaterFollowPolicy "" Sources/LCUpdaterFollowPolicy.m Sources/LCUpdaterVersionOrder.m Tests/LCUpdaterFollowPolicyTests.m
run_test LCUpdaterRingPolicy "-framework CoreGraphics" Sources/LCUpdaterRingPolicy.m Tests/LCUpdaterRingPolicyTests.m
run_test LCUpdaterRangeDownloadPolicy "" Sources/LCUpdaterRangeDownloadPolicy.m Tests/LCUpdaterRangeDownloadPolicyTests.m
run_test LCUpdaterBackgroundDownloadPolicy "" Sources/LCUpdaterBackgroundDownloadPolicy.m Tests/LCUpdaterBackgroundDownloadPolicyTests.m
run_test LCUpdaterTweakConflictPolicy "" Sources/LCUpdaterTweakConflictPolicy.m Tests/LCUpdaterTweakConflictPolicyTests.m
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
run_test LCUpdaterCardHeightPolicy "" Sources/LCUpdaterCardHeightPolicy.m Tests/LCUpdaterCardHeightPolicyTests.m
run_test LCUpdaterOrchestration "" Sources/LCUpdaterSyncPayload.m Sources/LCUpdaterVersionOrder.m Sources/LCUpdaterBatchPolicy.m Sources/LCUpdaterSafeValuePolicy.m Sources/LCUpdaterSelfUpdatePolicy.m Tests/LCUpdaterOrchestrationTests.m

finish_tests
