#!/bin/bash
# Runs a command, mirrors its output, and on failure condenses compiler / test
# errors into one GitHub annotation so they can be read without opening the log.
set -uo pipefail
# The log of the most recent command is kept where later CI steps can read it.
LOG="${RUNNER_TEMP:-$(mktemp -d)}/ci-run.log"
"$@" 2>&1 | tee "$LOG"
STATUS=${PIPESTATUS[0]}
if [ "$STATUS" -ne 0 ] && [ -n "${GITHUB_ACTIONS:-}" ]; then
  SUMMARY="$(grep -E "error:|error -|XCTAssert|Fatal error|failed -|fatal:" "$LOG" \
    | sed -e "s|$PWD/||g" | awk '!seen[$0]++' | head -n 120)"
  if [ -z "$SUMMARY" ]; then
    SUMMARY="$(tail -n 60 "$LOG")"
  fi
  ENC="${SUMMARY//'%'/%25}"
  ENC="${ENC//$'\r'/%0D}"
  ENC="${ENC//$'\n'/%0A}"
  echo "::error title=$* failed::$ENC"
fi
exit "$STATUS"
