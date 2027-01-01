#!/bin/bash
# Startet die App im Simulator, bedient sie einmal durch und prüft das Ergebnis.
set -euo pipefail
ID=com.rocketfernlabs.oeffiplaner
DEV=$(xcrun simctl list devices available | grep -E "iPhone" | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl boot "$DEV" || true
xcrun simctl bootstatus "$DEV" -b
xcrun simctl install "$DEV" sim/Build/Products/Debug-iphonesimulator/OeffiPlaner.app
xcrun simctl privacy "$DEV" grant location "$ID"
xcrun simctl location "$DEV" set 48.2085,16.3721
SIMCTL_CHILD_OEFFI_PROBE=1 xcrun simctl launch "$DEV" "$ID"
DOCS="$(xcrun simctl get_app_container "$DEV" "$ID" data)/Documents"
for _ in $(seq 1 50); do [ -f "$DOCS/probe.json" ] && break; sleep 5; done
mkdir -p probelauf
xcrun simctl io "$DEV" screenshot probelauf/bildschirm.png || true
cp "$DOCS"/* probelauf/ || true
cat probelauf/probe.json
python3 - <<'PY'
import json
r = json.load(open("probelauf/probe.json"))
s, a = r["start"], r["route"]
assert "viewport-fit=cover" in s["viewport"] and s["ansagen"] and s["standortRecht"] == "granted", s
assert abs(s["standort"][0] - 48.2085) < 0.01, s
assert len(s["reiter"]) == 5, s
assert r["suche"]["gefunden"], r["suche"]
assert a["glocke"] and a["mitteilungenAn"] and r["geplant"] and r["bildschirmWach"], (a, r["geplant"])
print("Probelauf in Ordnung:", len(r["geplant"]), "Mitteilungen geplant")
PY
