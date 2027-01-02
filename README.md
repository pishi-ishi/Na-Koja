# Na Koja

A sailing instrument and race recorder for iPhone. **Not for safety-critical navigation.**

**V1:** records GPS, compass and motion; replays recordings; exports GPX, CSV and JSON.

**V2:** portrait instrument screen with heading, speed and heel; calibration.

**V3 (this version):** start line pings, distance and time to line, countdown, OCS.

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

## Install without Xcode

Every CI run builds an unsigned `NaKoja.ipa`: open the latest green run under Actions while signed
in to GitHub, and download `NaKoja-iPhone-app`. A sideloading tool such as Sideloadly signs it with
your Apple ID and installs it from Windows or an older Mac. The same 7-day limit applies.
These tools are not made by Apple and ask for your Apple ID, so consider using a spare one.

## Set up on the boat

Mount the phone upright, screen facing aft, away from magnets (including MagSafe mounts), speakers
and steel. Then open the menu > Calibrate:

1. **Heel:** boat upright, crew centred, press Set zero heel. Redo it whenever the phone is remounted.
2. **Heading:** motor straight above 2 knots with little wind or current, then Match heading to COG.

Heel is positive to starboard in exports. 3. **Bow position:** measure from the phone to the bow, and from the centreline to the phone.

## Start line

Open **Start line** at the top of the screen.

1. With the bow at the pin, press **Ping pin**. With the bow at the committee boat, press **Ping boat**.
   The course side is worked out from these: the pin is on the left looking up the course. If it is laid
   the other way round, use the "..." menu > Swap ends.
2. Press **Start 5:00** at the warning signal. **Sync** goes to the nearest whole minute.
3. **To line** is from the nearest part of the hull. **Burn** is the time to lose; **Late** is the time you are short.
4. At the gun the screen turns red for OCS, or orange if it is within GPS error (half of what the phone reports, at least 2 m), where only the
   race committee can say. It turns green once the whole hull is back behind the line.

There is no OCS alarm unless the timer is running. Without it, crossing the line only gives two beeps.
To try this on land, turn on **Calibrate > Testing on foot**, and use the "..." menu for a 1-minute start
or to hear the alarm. Turn **Testing on foot** off before sailing.

It cannot see the race committee's signals, and phone GPS can be wrong. Check that your class and sailing
instructions allow GPS start aids.

## Notes

Bearings on screen are magnetic unless you turn that off
in the menu. Exports give heading both ways; COG in exports is always true.

The screen stays on whenever the app is open. In strong sun that adds heat: shade the phone, take off its
case and lower the brightness. The app warns when iOS says the phone is hot.

## Layout

- `Core/`: Swift with no Apple UI or sensor code: file format, readings, replay, export. Runs on Linux too.
- `ios/`: the iPhone app: sensors and screens.
- `ci/`: runs the app in the Simulator and checks its exports.

`swift test --package-path Core` runs the core tests.

## Recording format (`.nkj`)

One JSON object per line, appended as it happens, so a crash loses about a second. `k` is the kind:
`header`, `calibration`, `start`, `fix`, `motion`, `heading`, `event`. Times are Unix seconds, speeds m/s, angles degrees.
Motion is in the phone's axes, so heel can be calculated later from V1 recordings.
See `Core/Sources/NaKojaCore/Records.swift`.

In the CSV, `heading_*` is the boat; `phone_heading_*` is the phone's own uncorrected compass.

Recordings are private and this repository is public, so `.gitignore` excludes them.
