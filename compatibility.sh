#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Only one test at a time can own the keyboard.
if [[ $# == 0 ]]; then
  set -- finder safari chrome textedit settings spotlight
fi
status=0
mkdir -p outputs
report="outputs/matrix-$(date +%Y%m%d-%H%M%S).md"
echo "# Keyloom compatibility — macOS $(sw_vers -productVersion)" > "$report"
for scenario in ru uk en keep; do
  echo "Keyloom compatibility: $scenario"
  {
    echo
    echo "## $scenario"
    echo
    echo '| Field | Result | AX / reason | ms |'
    echo '|---|---|---|---:|'
  } >> "$report"
  if swift tests/compatibility.swift "$scenario" "$@" | tee -a "$report"; then
    continue
  else
    code=$?
    if [[ $code != 1 ]]; then exit "$code"; fi
    status=1
  fi
done
echo "Report: $report"
exit "$status"
