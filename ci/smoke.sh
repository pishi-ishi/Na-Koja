#!/bin/bash
# Runs the app in an iPhone Simulator with a moving simulated GPS and checks what it exports.
set -euo pipefail
app=$1
id=io.github.pishi-ishi.nakoja
mkdir -p smoke
udid=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
print(next(d["udid"] for r, ds in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in ds if d["name"].startswith("iPhone")))')
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$app"
xcrun simctl privacy "$udid" grant location "$id"
xcrun simctl location "$udid" start --speed=3 --interval=1 50.7400,-1.3800 50.7600,-1.3800
xcrun simctl launch "$udid" "$id" -smokeTest
sleep 12
xcrun simctl io "$udid" screenshot smoke/recording.png
docs=$(xcrun simctl get_app_container "$udid" "$id" data)/Documents
for _ in $(seq 60); do [ -e "$docs/smoke-done" ] && break; sleep 1; done
sleep 5
xcrun simctl io "$udid" screenshot smoke/replay.png
cp -R "$docs/." smoke/
[ -e "$docs/smoke-done" ] || { echo "The app never finished"; exit 1; }
python3 ci/check_exports.py smoke
