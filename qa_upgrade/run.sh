#!/usr/bin/env bash
# Plays the update from v1.70.0 on the booted emulator; see README.md.
# Needs before.apk, after.apk and published.apk in $APKS, and the dApp peer's
# npm package. Prints only the scenario's markers.
set -Eeuo pipefail
trap 'echo "run.sh stopped at line $LINENO."' ERR

pkg=com.example.mobile_wallet_demo
here="$(cd "$(dirname "$0")" && pwd)"
adb get-serialno | grep -Eq '^emulator-[0-9]+$' || { echo 'Emulators only.' >&2; exit 2; }

online() {
  adb shell -n svc wifi enable
  adb shell -n svc data enable
}
offline() {
  adb shell -n svc wifi disable
  adb shell -n svc data disable
}

# The interface the emulator would send through, as in "dev wlan0".
route() {
  adb shell -n ip route get 1.1.1.1 2>/dev/null | grep -oE 'dev [a-z0-9_]+' || echo none
}

shown=0
new_markers() {
  local lines
  lines="$(adb logcat -d -s flutter:I | grep -oE 'QAUP_[A-Z]+_[A-Za-z0-9_]+' || true)"
  tail -n "+$((shown + 1))" <<<"$lines" | sed '/^$/d'
}

# start_until <last marker> <seconds>: starts the app, switches the network
# when the scenario asks for it, and stops at the marker, a failure or a crash.
start_until() {
  local goal="$1" begun=$SECONDS deadline=$((SECONDS + $2)) marker found seen='' via='' now
  adb logcat -c
  shown=0
  # Not -W: it reports a timeout when a debug build is slow to draw.
  adb shell am start "$pkg/.MainActivity" >/dev/null
  while ((SECONDS < deadline)); do
    now="$(route)"
    [[ $now == "$via" ]] || echo "network: $now"
    via="$now"
    found="$(new_markers)"
    while read -r marker; do
      [[ -n $marker ]] || continue
      shown=$((shown + 1))
      echo "$marker"
      case "$marker" in
        QAUP_NEED_ONLINE_*) online ;;
        QAUP_NEED_OFFLINE) offline ;;
        QAUP_FAIL_*) return 1 ;;
        "$goal") return 0 ;;
      esac
    done <<<"$found"
    if adb shell -n pidof "$pkg" >/dev/null; then
      seen=yes
    elif [[ -n $seen ]] || ((SECONDS - begun > 60)); then
      echo 'The app is not running.'
      adb logcat -d -b crash | grep -oE 'FATAL EXCEPTION|signal [0-9]+ \([A-Z]+\)' | head -3 || true
      return 1
    fi
    sleep 1
  done
  echo "No $goal in time."
  return 1
}

installed_at() {
  adb shell dumpsys package "$pkg" | grep -oE 'firstInstallTime=.*'
}

# The scenario's markers must not be pushed out by other output.
adb logcat -G 16M

if [[ ${CHECK_RELEASE:-false} == true ]]; then
  # This is the disposable emulator, before either test wallet is created.
  # Keep the launch check's logcat and screenshot on the runner.
  APK="$APKS/launch.apk" OUT_DIR="$APKS/launch-logs" \
    bash "$here/../scripts/android_launch_check.sh" >"$APKS/launch.log" 2>&1
  adb uninstall "$pkg" >/dev/null
  echo 'QAUP_PASS_RELEASE_LAUNCH'
fi

echo '== The published APK does not take the update: another signature'
adb install "$APKS/published.apk" >/dev/null
refusal="$(adb install -r "$APKS/after.apk" 2>&1 || true)"
if [[ $refusal != *INSTALL_FAILED_UPDATE_INCOMPATIBLE* ]]; then
  echo 'Expected INSTALL_FAILED_UPDATE_INCOMPATIBLE.'
  exit 1
fi
echo 'INSTALL_FAILED_UPDATE_INCOMPATIBLE'
adb uninstall "$pkg" >/dev/null

echo '== v1.70.0, built here: a wallet under a PIN the keypad cannot type'
adb install "$APKS/before.apk" >/dev/null
start_until QAUP_PASS_BEFORE_DONE 1500
first_installed="$(installed_at)"
adb shell am force-stop "$pkg"

echo '== The fixed app over it, data kept'
adb install -r "$APKS/after.apk" >/dev/null
[[ "$(installed_at)" == "$first_installed" ]]
start_until QAUP_PASS_PIN_DONE 2400
adb shell am force-stop "$pkg"

echo '== A cold start without a network, then the relay'
adb reverse tcp:18374 tcp:18374 >/dev/null
NET=eth node "$here/../qa170/peer.cjs" >/dev/null 2>&1 &
peer=$!
trap 'kill "$peer" 2>/dev/null || true; online' EXIT
offline
sleep 5
if adb shell ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1; then
  echo 'The emulator is still online.'
  exit 1
fi
start_until QAUP_PASS_AFTER_DONE 2400
