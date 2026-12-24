# Na Koja

A sailing instrument and race recorder for iPhone. **Not for safety-critical navigation.**

**V1 (this version):** records GPS, compass and motion; shows SOG, COG, distance and time;
replays recordings; exports GPX, CSV and JSON.
**V2:** heel, heading, mounting calibration, large instrument display.
**V3:** start line pings, distance and time to line, countdown, OCS.
**V4:** analytics.

## Install on your iPhone (free Apple ID)

1. Open `ios/NaKoja.xcodeproj` in Xcode (26 or later, new enough for your iPhone's iOS).
2. In Xcode > Settings > Accounts, add your Apple ID.
3. Select the NaKoja target > Signing & Capabilities, and choose your Personal Team.
   If the bundle identifier is taken, change it to something of your own.
4. Connect the iPhone and turn on Settings > Privacy & Security > Developer Mode.
5. Pick the iPhone as the destination and press Run. The first time, trust the developer in
   Settings > General > VPN & Device Management.

With a free Apple ID the app stops opening after 7 days. Press Run again to renew it.
Recordings are kept as long as you don't delete the app.

## Layout

- `Core/`: Swift with no Apple UI or sensor code: file format, readings, replay, export. Runs on Linux too.
- `ios/`: the iPhone app: sensors and screens.
- `ci/`: runs the app in the Simulator and checks its exports.

`swift test --package-path Core` runs the core tests.

## Recording format (`.nkj`)

One JSON object per line, appended as it happens, so a crash loses about a second. `k` is the kind:
`header`, `fix`, `motion`, `heading`, `event`. Times are Unix seconds, speeds m/s, angles degrees.
Motion is in the phone's axes, so heel can be calculated later from V1 recordings.
See `Core/Sources/NaKojaCore/Records.swift`.

In the CSV, `phone_heading_*` is where the phone points, not the boat; boat heading arrives in V2.

Recordings are private and this repository is public, so `.gitignore` excludes them.
