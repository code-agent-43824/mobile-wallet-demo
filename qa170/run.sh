#!/usr/bin/env bash
set -euo pipefail
cd release
umask 077
adb get-serialno | grep -Eq '^emulator-[0-9]+$'
pkg=com.example.mobile_wallet_demo
adb install /tmp/wallet.apk >/dev/null
adb shell am start -W "$pkg/.MainActivity" | grep 'Status: ok'
sleep 30
adb shell pidof "$pkg" | grep -q '[0-9]'
echo 'PASS release APK process alive 30s'
adb uninstall "$pkg" >/dev/null
peer=''
if [[ $NET != pin && $NET != flows ]]; then
  adb reverse tcp:18374 tcp:18374
  node ../qa170/peer.cjs > /tmp/peer-qa.log 2>&1 &
  peer=$!
fi
cleanup_qa() {
  if [[ -n "$peer" ]]; then kill "$peer" 2>/dev/null || true; fi
  rm -f /tmp/{wallet-qa,peer-qa}.log /tmp/qa-syntax integration_test/testnet170_test.dart
}
trap cleanup_qa EXIT
status=0
echo 'BEGIN testnet-only integration build'
# Safe diagnostics: only static categories, exception types and test line numbers.
if ! dart format --output=none integration_test/testnet170_test.dart > /tmp/qa-syntax 2>&1; then
  echo 'Invalid Dart syntax'
  grep -Eo 'line [0-9]+, column [0-9]+' /tmp/qa-syntax || true
  exit 1
fi
flutter test integration_test/testnet170_test.dart -d emulator-5554 --timeout 40m --dart-define-from-file=dart_defines.json --reporter expanded > /tmp/wallet-qa.log 2>&1 || status=$?
# Only short pre-defined stage names may leave the disposable runner.
grep -oE 'QA170_(BEGIN|PASS|FAIL|CHECK)_[A-Z0-9_]+' /tmp/wallet-qa.log | uniq || true
if ! grep -q QA170_PASS_DONE /tmp/wallet-qa.log; then
  echo 'Missing completion marker. Check last stage, build and runner.'
  grep -oE 'testnet170_test.dart:[0-9]+:[0-9]+: Error: [a-zA-Z ]{1,32}|Error: (Type |Undefined name |The method |Method not found|Could not resolve)|BUILD FAILED|Gradle task assembleDebug failed|TimeoutException|SocketException' /tmp/wallet-qa.log | sort -u || true
  exit 1
fi
exit "$status"
