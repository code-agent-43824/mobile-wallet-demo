#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
cp qa170/tonconnect/{package.json,package-lock.json,peer.cjs} qa170/verify_ton.cjs "$work/"
npm ci --prefix "$work" --ignore-scripts --no-audit --no-fund
export TON_CONNECT_PEER="$work/peer.cjs"
flutter test --no-pub -r expanded test/manual/ton_connect.dart
