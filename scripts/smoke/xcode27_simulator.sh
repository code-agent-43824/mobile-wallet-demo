#!/usr/bin/env bash
# Local Xcode 27 check. Creates and later deletes its own simulator; existing
# simulators and their app data are left alone. Run from the repository root.
set -euo pipefail

if [ ! -f pubspec.yaml ] || [ ! -f dart_defines.json ]; then
  echo "Run this script from the repository root." >&2
  exit 2
fi

xcode_version="$(xcodebuild -version)"
xcode_version="${xcode_version%%$'\n'*}"
if [[ ! "$xcode_version" =~ ^Xcode[[:space:]]27([.]|$) ]]; then
  echo "Xcode 27 must be selected with xcode-select; found: $xcode_version" >&2
  exit 2
fi

export OUT_DIR="$(pwd)/build/smoke/xcode27-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT_DIR"
exec > >(tee "$OUT_DIR/run.log") 2>&1

echo "== Source and toolchain =="
git rev-parse HEAD
xcode-select -p
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
flutter --version

runtimes="$(xcrun simctl list runtimes available -j | python3 -c '
import json, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"]
            if r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
            and r.get("isAvailable", True)]
if not runtimes:
    sys.exit("no available iOS simulator runtime")
for runtime in sorted(runtimes, key=lambda r: tuple(map(int, r["version"].split("."))), reverse=True):
    print(runtime["identifier"])
')"
device_types="$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
import re
# Match the release smoke. Older runtimes can reject the Duo device
# type, so leave all the numbered iPhones as fallbacks for simctl create.
phones = []
for device in json.load(sys.stdin)["devicetypes"]:
    name = device["name"]
    match = re.match(r"iPhone (\d+)", name)
    if name == "iPhone Duo" or match:
        phones.append((name == "iPhone Duo", int(match[1]) if match else 0,
                       name, device["identifier"]))
if not phones:
    sys.exit("no iPhone simulator device type")
for _, _, _, identifier in sorted(phones, reverse=True):
    print(identifier)
')"

echo "== Isolated simulator =="
udid=""
while IFS= read -r runtime; do
  echo "Trying runtime: $runtime"
  while IFS= read -r device_type; do
    echo "Trying device type: $device_type"
    if created="$(xcrun simctl create "WalletDemo-Xcode27-$$" "$device_type" "$runtime" 2>>"$OUT_DIR/device-create-errors.log")"; then
      udid="$created"
      break 2
    fi
  done <<< "$device_types"
done <<< "$runtimes"
if [ -z "$udid" ]; then
  echo "No iPhone type is compatible with available iOS runtimes; see $OUT_DIR/device-create-errors.log" >&2
  exit 2
fi
echo "Runtime: $runtime"
echo "Device type: $device_type"
cleanup() {
  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  xcrun simctl delete "$udid" >/dev/null 2>&1 || true
}
trap cleanup EXIT
echo "UDID: $udid"

flutter pub get
flutter build ios --simulator --debug --dart-define-from-file=dart_defines.json
bash scripts/smoke/ios_simulator_smoke.sh build/ios/iphonesimulator/Runner.app "$udid"
echo "RESULT: Xcode 27 simulator launch, PIN lock and wallet persistence passed."
echo "Evidence: $OUT_DIR"
