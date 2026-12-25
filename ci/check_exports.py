"""Checks the smoke-test exports with independent parsers, and that they agree with each other."""
import csv, glob, json, sys
import xml.etree.ElementTree as ET

def only(ext):
    files = glob.glob(f"{sys.argv[1]}/*.{ext}")
    assert len(files) == 1, (ext, files)
    return files[0]

points = ET.parse(only("gpx")).getroot().findall(".//{*}trkpt")
rows = list(csv.DictReader(open(only("csv"))))
fixes = json.load(open(only("json")))["fixes"]
print(f"{len(points)} GPX points, {len(rows)} CSV rows, {len(fixes)} JSON fixes")
print("first and last:", rows[0], rows[-1], sep="\n")
assert len(points) == len(rows) == len(fixes) >= 10
for p, r, f in zip(points, rows, fixes):
    assert p.get("lat") == r["latitude"] and abs(float(r["latitude"]) - f["lat"]) < 1e-6
moved = (fixes[-1]["lat"] - fixes[0]["lat"]) * 60 * 1852
seconds = fixes[-1]["t"] - fixes[0]["t"]
print(f"moved {moved:.0f} m north in {seconds:.0f} s")
assert 2 < moved / seconds < 4, "simulated boat moves at 3 m/s"
