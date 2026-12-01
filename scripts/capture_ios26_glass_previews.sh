#!/usr/bin/env bash
# Capture a native UIKit/SwiftUI fixture using the production v42 layouts.
# This deliberately avoids the app's network, authentication and VLC services.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${1:?Supply the preview output directory}"
mkdir -p "$OUTPUT"
OUTPUT="$(cd "$OUTPUT" && pwd)"
APP="$OUTPUT/MixtapeGlassPreview.app"
mkdir -p "$APP"

xcrun simctl list runtimes --json > "$OUTPUT/available-runtimes.json"
xcrun simctl list devicetypes --json > "$OUTPUT/available-device-types.json"
SDK_PATH="$(xcrun --sdk iphonesimulator --show-sdk-path)"
ARCH="$(uname -m)"
xcrun swiftc -swift-version 6 -default-isolation MainActor -parse-as-library \
  -sdk "$SDK_PATH" -target "$ARCH-apple-ios26.0-simulator" \
  "$ROOT/SharedWidgets/MixtapeAppearance.swift" \
  "$ROOT/Views/SharedViews/MixtapeMusicDesign.swift" \
  "$ROOT/scripts/ios26-glass-preview.swift" \
  -o "$APP/MixtapeGlassPreview" 2>&1 | tee "$OUTPUT/fixture-build.log"

python3 - "$APP/Info.plist" <<'PY'
from pathlib import Path
import plistlib, sys
info = {
    "CFBundleIdentifier": "com.mixtape.glasspreview",
    "CFBundleExecutable": "MixtapeGlassPreview",
    "CFBundleName": "Mixtape Glass Preview",
    "CFBundleDisplayName": "Mixtape Preview",
    "CFBundlePackageType": "APPL",
    "CFBundleVersion": "50",
    "CFBundleShortVersionString": "1.0.42",
    "MinimumOSVersion": "26.0",
    "LSRequiresIPhoneOS": True,
    "UIDeviceFamily": [1],
    "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait"],
    "UILaunchScreen": {},
    "UIApplicationSceneManifest": {
        "UIApplicationSupportsMultipleScenes": False,
        "UISceneConfigurations": {},
    },
}
Path(sys.argv[1]).write_bytes(plistlib.dumps(info))
PY
codesign --force --sign - --timestamp=none "$APP"

python3 - "$OUTPUT" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
runtimes = json.loads((root / "available-runtimes.json").read_text())["runtimes"]
choices = [r for r in runtimes if r.get("isAvailable") and r.get("version", "").startswith("26.") and ".iOS-" in r.get("identifier", "")]
if not choices:
    (root / "capture-report.json").write_text(json.dumps({
        "status": "runtime-unavailable", "fixtureCompiled": True,
        "nativeUIKitScreenshotsCaptured": False,
        "reason": "No installed and available iOS 26 runtime; no substitute runtime was used",
    }, indent=2) + "\n")
    raise SystemExit(0)
runtime = max(choices, key=lambda r: (r["version"] == "26.2", tuple(map(int, r["version"].split(".")))))
types = json.loads((root / "available-device-types.json").read_text())["devicetypes"]
preferred = ("iPhone-17-Pro", "iPhone-16-Pro", "iPhone-15-Pro", "iPhone-14-Pro")
device = next((t["identifier"] for name in preferred for t in types if t["identifier"].endswith("." + name)), None)
if device is None:
    raise RuntimeError("No suitable iPhone simulator device type")
(root / "selected-runtime.json").write_text(json.dumps({"runtime": runtime["identifier"], "version": runtime["version"], "deviceType": device}, indent=2) + "\n")
PY

if [ ! -f "$OUTPUT/selected-runtime.json" ]; then
  echo '::notice::The iOS 26 fixture compiled, but no installed iOS 26 runtime is available for screenshots.'
  exit 0
fi
RUNTIME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtime"])' "$OUTPUT/selected-runtime.json")"
DEVICE_TYPE="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deviceType"])' "$OUTPUT/selected-runtime.json")"
SIMULATOR="$(xcrun simctl create Mixtape-v42-Glass-Preview "$DEVICE_TYPE" "$RUNTIME")"
cleanup() {
  xcrun simctl shutdown "$SIMULATOR" >/dev/null 2>&1 || true
  xcrun simctl delete "$SIMULATOR" >/dev/null 2>&1 || true
}
trap cleanup EXIT
xcrun simctl boot "$SIMULATOR"
xcrun simctl bootstatus "$SIMULATOR" -b
xcrun simctl status_bar "$SIMULATOR" override --time '9:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState charged --batteryLevel 100 || true
xcrun simctl install "$SIMULATOR" "$APP"

capture() {
  local name="$1"
  local theme="$2"
  shift 2
  xcrun simctl ui "$SIMULATOR" appearance "$theme"
  xcrun simctl launch --terminate-running-process "$SIMULATOR" com.mixtape.glasspreview \
    --theme "$theme" "$@" >> "$OUTPUT/fixture-launch.log" 2>&1
  sleep 3
  xcrun simctl io "$SIMULATOR" screenshot "$OUTPUT/$name.png"
}
for theme in dark light; do
  capture "ios26-home-$theme" "$theme" --screen home
  capture "ios26-player-$theme" "$theme" --screen player
  capture "ios26-player-reduced-transparency-$theme" "$theme" --screen player --reduce-transparency true
  capture "ios26-player-large-text-$theme" "$theme" --screen player --large-text
  capture "ios26-queue-large-text-$theme" "$theme" --screen player --large-text --panel queue
  capture "ios26-lyrics-large-text-$theme" "$theme" --screen player --large-text --panel lyrics
  capture "ios26-home-no-track-$theme" "$theme" --screen home --no-track
done

python3 - "$OUTPUT" "$ROOT" <<'PY'
from pathlib import Path
import hashlib, json, subprocess, sys
output, repo = map(Path, sys.argv[1:])
selected = json.loads((output / "selected-runtime.json").read_text())
images = sorted(output.glob("ios26-*.png"))
if len(images) != 14:
    raise RuntimeError("Expected fourteen native iOS 26 fixture screenshots")
report = {
    "status": "captured", "fixtureCompiled": True,
    "sourceCommit": subprocess.check_output(["git", "-C", str(repo), "rev-parse", "HEAD"], text=True).strip(),
    "runtime": selected, "nativeUIKitScreenshotsCaptured": True,
    "physicalIPhone": False, "fullMixtapeAppExecuted": False,
    "usesProductionSharedLayouts": True, "demonstrationMetadata": True,
    "accessibilityScenarios": "Private preview override exercises the shared reduced-transparency fallback; global UIKit accessibility preferences were not changed",
    "screenshots": [{"name": p.name, "sha256": hashlib.sha256(p.read_bytes()).hexdigest()} for p in images],
}
(output / "capture-report.json").write_text(json.dumps(report, indent=2) + "\n")
PY
