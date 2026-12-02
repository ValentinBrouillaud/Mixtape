#!/usr/bin/env bash
# Launch the actual packaged app, without importing credentials or demo fixtures.
set -euo pipefail
APP="${1:?Supply Mixtape.app}"
OUTPUT="${2:?Supply the diagnostic directory}"
mkdir -p "$OUTPUT"
xcrun simctl list runtimes --json > "$OUTPUT/available-runtimes.json"
xcrun simctl list devicetypes --json > "$OUTPUT/available-devices.json"
python3 - "$OUTPUT" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
runtimes = json.loads((out / 'available-runtimes.json').read_text())['runtimes']
choices = [r for r in runtimes if r.get('isAvailable') and r.get('version', '').startswith('26.') and '.iOS-' in r.get('identifier', '')]
if not choices: raise RuntimeError('No available iOS 26 runtime for the real app smoke test')
runtime = max(choices, key=lambda r: (r['version'] == '26.2', tuple(map(int, r['version'].split('.')))))
types = json.loads((out / 'available-devices.json').read_text())['devicetypes']
device = next(t['identifier'] for suffix in ('iPhone-17-Pro', 'iPhone-16-Pro', 'iPhone-15-Pro') for t in types if t['identifier'].endswith('.' + suffix))
(out / 'selected-runtime.json').write_text(json.dumps({'runtime': runtime['identifier'], 'version': runtime['version'], 'deviceType': device}, indent=2) + '\n')
PY
RUNTIME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["runtime"])' "$OUTPUT/selected-runtime.json")"
TYPE="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["deviceType"])' "$OUTPUT/selected-runtime.json")"
DEVICE="$(xcrun simctl create Mixtape-v42-Appetize-Smoke "$TYPE" "$RUNTIME")"
cleanup() {
  xcrun simctl shutdown "$DEVICE" >/dev/null 2>&1 || true
  xcrun simctl delete "$DEVICE" >/dev/null 2>&1 || true
}
trap cleanup EXIT
xcrun simctl boot "$DEVICE"
xcrun simctl bootstatus "$DEVICE" -b
xcrun simctl install "$DEVICE" "$APP"
xcrun simctl launch "$DEVICE" com.alexcding.mixtape | tee "$OUTPUT/launch-result.txt"
sleep 15
xcrun simctl spawn "$DEVICE" launchctl list > "$OUTPUT/simulator-processes.txt"
xcrun simctl io "$DEVICE" screenshot "$OUTPUT/v42-real-app-launch.png"
python3 - "$OUTPUT" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
processes = [line for line in (out / 'simulator-processes.txt').read_text().splitlines() if 'UIKitApplication:com.alexcding.mixtape[' in line]
assert any(line.split()[0].isdigit() and int(line.split()[0]) > 0 for line in processes), 'The real app is no longer running after startup'
report = {'realAppExecuted': True, 'processAliveAfterSeconds': 15, 'runtime': json.loads((out / 'selected-runtime.json').read_text()), 'credentialsImported': False, 'googleAuthenticationTested': False, 'appetizeServiceTested': False, 'audioPlaybackTested': False}
(out / 'real-app-smoke.json').write_text(json.dumps(report, indent=2) + '\n')
print('The real v42 app launched and remained running on the ARM64 iOS Simulator.')
PY
