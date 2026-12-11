#!/bin/bash
# screenshots.sh <udid> <bundle> <wait-seconds> "name|launch args" ...
set -uo pipefail
cd "$(dirname "$0")/.."
UDID=$1; BUNDLE=$2; WAIT=$3; shift 3
for spec in "$@"; do
  name=${spec%%|*}; args=${spec#*|}
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  # shellcheck disable=SC2086
  xcrun simctl launch "$UDID" "$BUNDLE" $args >/dev/null || { echo "launch failed: $name"; continue; }
  sleep "$WAIT"
  xcrun simctl io "$UDID" screenshot "docs/screenshots/$name.png" >/dev/null 2>&1 && echo "captured $name"
done
