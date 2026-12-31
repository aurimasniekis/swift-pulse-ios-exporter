#!/usr/bin/env bash
# Regenerates the README screenshots in docs/images from the app's demo data (no network, no permissions).
#
#   scripts/screenshots.sh ["iPhone 17"] [width]
#   OUT_DIR=build/app-store/iphone scripts/screenshots.sh "iPhone 18 Pro Max" 0
#
# Runs PulseExporterUITests/ScreenshotTests on the given simulator, exports the attachments from the result bundle and
# scales them to the given width (default 400 px; 0 keeps the simulator's full resolution, as App Store Connect needs).
# Images go to docs/images unless OUT_DIR is set.
set -euo pipefail

DEVICE="${1:-iPhone 17}"
WIDTH="${2:-400}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# A clean status bar (9:41, full signal and battery) on the target simulator.
UDID="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for d in devices:
        if d["name"] == name and "iOS" in runtime:
            print(d["udid"]); sys.exit(0)
' "$DEVICE")"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiBars 3 --cellularMode active \
  --cellularBars 4 --batteryState charged --batteryLevel 100
trap 'xcrun simctl status_bar "$UDID" clear; rm -rf "$WORK"' EXIT

TEST_RUNNER_PULSE_SCREENSHOTS=1 xcodebuild test \
  -project "$ROOT/PulseExporter.xcodeproj" -scheme PulseExporter \
  -destination "platform=iOS Simulator,id=$UDID" \
  -only-testing:PulseExporterUITests/ScreenshotTests \
  -resultBundlePath "$WORK/result.xcresult" \
  CODE_SIGNING_ALLOWED=NO >"$WORK/xcodebuild.log" 2>&1 || { tail -40 "$WORK/xcodebuild.log"; exit 1; }

xcrun xcresulttool export attachments --path "$WORK/result.xcresult" --output-path "$WORK/attachments" >/dev/null

OUT="${OUT_DIR:-$ROOT/docs/images}"
mkdir -p "$OUT"
python3 - "$WORK/attachments" "$OUT" <<'PY'
import json, os, re, shutil, sys
src, dst = sys.argv[1], sys.argv[2]
for test in json.load(open(os.path.join(src, "manifest.json"))):
    for a in test.get("attachments", []):
        name = re.sub(r"_\d+_[0-9A-F-]+$", "", a["suggestedHumanReadableName"].rsplit(".", 1)[0])
        shutil.copy(os.path.join(src, a["exportedFileName"]), os.path.join(dst, f"{name}.png"))
        print(os.path.join(dst, f"{name}.png"))
PY

if [ "$WIDTH" != 0 ]; then
  for f in "$OUT"/*.png; do
    [ "$(basename "$f")" = "icon.png" ] && continue
    sips --resampleWidth "$WIDTH" "$f" >/dev/null
  done
fi
