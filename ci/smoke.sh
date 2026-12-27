#!/bin/bash
# Runs the app in an iPhone Simulator with a moving simulated GPS and checks what it exports.
set -euo pipefail
app=$1
id=io.github.pishi-ishi.nakoja
mkdir -p smoke
udid=$(xcrun simctl create smoke "iPhone 13")
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" "$app"
xcrun simctl privacy "$udid" grant location "$id"
xcrun simctl location "$udid" start --speed=3 --interval=1 50.7400,-1.3800 50.7600,-1.3800
xcrun simctl launch "$udid" "$id" -smokeTest
docs=$(xcrun simctl get_app_container "$udid" "$id" data)/Documents
for _ in $(seq 400); do
  [ -e "$docs/smoke-done" ] && break
  for request in "$docs"/photograph-*; do
    [ -e "$request" ] || continue
    xcrun simctl io "$udid" screenshot "smoke/${request##*photograph-}.png"
    rm "$request"
  done
  sleep 0.3
done
cp -R "$docs/." smoke/
[ -e "$docs/smoke-done" ] || { echo "The app never finished"; exit 1; }
cat smoke/raw-location.txt || true; echo
# Small copies in the log, so the screens can be reviewed without downloading the artifact.
mkdir -p build/small
for shot in smoke/*.png; do
  name=$(basename "$shot" .png)
  sips -s format jpeg -s formatOptions 45 --resampleWidth 390 "$shot" --out "build/small/$name.jpg" >/dev/null
  echo "SHOT $name $(base64 -i "build/small/$name.jpg" | tr -d '\n')"
done
# The home screen, to see the app's icon.
xcrun simctl terminate "$udid" "$id"
sleep 3
xcrun simctl io "$udid" screenshot smoke/home.png
python3 ci/check_exports.py smoke
