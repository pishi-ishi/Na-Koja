"""Checks the smoke-test exports with independent parsers, and that they agree with each other."""
import csv, glob, json, sys
import xml.etree.ElementTree as ET

def only(ext):
    files = glob.glob(f"{sys.argv[1]}/*.{ext}")
    assert len(files) == 1, (ext, files)
    return files[0]

points = ET.parse(only("gpx")).getroot().findall(".//{*}trkpt")
rows = list(csv.DictReader(open(only("csv"))))
session = json.load(open(only("json")))
fixes = session["fixes"]
print(f"{len(points)} GPX points, {len(rows)} CSV rows, {len(fixes)} JSON fixes")
print("first and last:", rows[0], rows[-1], sep="\n")
assert len(points) == len(rows) == len(fixes) >= 10
for p, r, f in zip(points, rows, fixes):
    assert p.get("lat") == r["latitude"] and abs(float(r["latitude"]) - f["lat"]) < 1e-6
moved = (fixes[-1]["lat"] - fixes[0]["lat"]) * 60 * 1852
seconds = fixes[-1]["t"] - fixes[0]["t"]
print(f"moved {moved:.0f} m north in {seconds:.0f} s")
assert 2 < moved / seconds < 4, "simulated boat moves at 3 m/s"
speeds = [float(r["sog_knots"]) for r in rows if r["sog_knots"]]
courses = [float(r["cog_deg"]) for r in rows if r["cog_deg"]]
print(f"{len(speeds)} speeds, {len(courses)} courses, last: {speeds[-1:]} kn {courses[-1:]} deg")
assert len(speeds) >= 10 and abs(speeds[-1] - 5.83) < 0.6, "3 m/s is 5.83 knots"
assert len(courses) >= 10 and min(courses[-1], 360 - courses[-1]) < 5, "simulated boat goes north"
events = [e["type"] for e in session["events"]]
to_line = [float(r["distance_to_line_m"]) for r in rows if r["distance_to_line_m"]]
print("events:", events, "distance to line from", to_line[0], "to", to_line[-1])
assert "ocs" in events, "the simulated boat is 12 m over at the gun"
at_gun = min((p for p in session["track"] if "distanceToLine" in p and "timeToGun" in p), key=lambda p: abs(p["timeToGun"]))
print("nearest the gun:", at_gun)
assert abs(at_gun["distanceToLine"] + 12 - 3 * at_gun["timeToGun"]) < 4
