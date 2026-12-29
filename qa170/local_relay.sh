#!/usr/bin/env bash
# Manual, sign-only WalletConnect QA. Keep logs and npm out of the checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
case "${1:-}" in
  btc) label=BTC; network=btc; script=bitcoin_relay; description='Bitcoin testnet4' ;;
  permit) label=PERMIT; network=permit; script=permit_relay; description='Ethereum Sepolia Permit' ;;
  *) echo "Usage: $0 btc|permit" >&2; exit 2 ;;
esac
work="$(mktemp -d)"
peer=''
stop_peer() {
  if [[ -n "$peer" ]]; then
    kill "$peer" 2>/dev/null || true
    wait "$peer" 2>/dev/null || true
    peer=''
  fi
}
cleanup_local_relay() {
  stop_peer
  rm -rf -- "$work"
}
trap cleanup_local_relay EXIT
cp qa170/{peer.cjs,permit.cjs,permit.test.cjs,bitcoin_psbt.cjs,bitcoin_psbt.test.cjs,verify_message.cjs,verify_ton.cjs,package.json,package-lock.json} "$work/"
npm ci --prefix "$work" --ignore-scripts --no-audit --no-fund
node --test "$work/bitcoin_psbt.test.cjs" "$work/permit.test.cjs"
flutter pub get --enforce-lockfile
for wallet in 1 2; do
  echo "$description / wallet $wallet"
  NET="$network" LOCAL_BTC_PSBT=1 NODE_USE_ENV_PROXY=1 node "$work/peer.cjs" >"$work/peer.log" 2>&1 &
  peer=$!
  sleep 1
  kill -0 "$peer" || { echo 'Local dApp exited. Check Node.js and port 18374.' >&2; exit 1; }
  rc=0
  WALLET="$wallet" flutter test --no-pub -r expanded "test/manual/$script.dart" >"$work/ui.log" 2>&1 || rc=$?
  grep -Eo "LOCAL_${label}_(RELAY|PAIR|ACCOUNT|REQUEST|REVIEW|SIGN|REPLY|PSBT_REVIEW|PSBT_SIGN|PSBT_REPLY|DISCONNECT|DONE)$" "$work/ui.log" || true
  if ((rc != 0)) || ! grep -q "^LOCAL_${label}_DONE$" "$work/ui.log" || ! kill -0 "$peer"; then
    echo 'Local relay check failed. The last marker shows the step reached.' >&2
    exit 1
  fi
  stop_peer
done
