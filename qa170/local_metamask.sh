#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
cp qa170/metamask/{package.json,package-lock.json,peer.cjs} "$work/"
npm ci --prefix "$work" --ignore-scripts --no-audit --no-fund
export METAMASK_QR_PEER="$work/peer.cjs"
flutter test --no-pub -r expanded test/manual/metamask_airgap.dart
