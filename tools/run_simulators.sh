#!/bin/bash
# Boots a paired iPhone + Apple Watch simulator, builds, installs and launches both apps.
set -euo pipefail
cd "$(dirname "$0")/.."
read -r WATCH PHONE < <(xcrun simctl list pairs -j | python3 -c '
import json, sys
pairs = [p for p in json.load(sys.stdin)["pairs"].values() if "unavailable" not in p["state"]]
pairs.sort(key=lambda p: p["phone"]["state"] != "Booted")
print(pairs[0]["watch"]["udid"], pairs[0]["phone"]["udid"])')
echo "phone $PHONE watch $WATCH"
xcrun simctl boot "$PHONE" 2>/dev/null || true
xcrun simctl boot "$WATCH" 2>/dev/null || true
xcrun simctl bootstatus "$PHONE" -b >/dev/null
xcrun simctl bootstatus "$WATCH" -b >/dev/null
xcodebuild -project CardioSense.xcodeproj -scheme CardioSense -destination "id=$PHONE" -derivedDataPath build -quiet build
xcrun simctl install "$PHONE" build/Build/Products/Debug-iphonesimulator/CardioSense.app
xcrun simctl install "$WATCH" build/Build/Products/Debug-watchsimulator/CardioSenseWatch.app
open -a "$(xcode-select -p)/../Applications/DeviceHub.app" 2>/dev/null || open -a Simulator
xcrun simctl launch "$PHONE" com.cardiosense.research
xcrun simctl launch "$WATCH" com.cardiosense.research.watchkitapp
