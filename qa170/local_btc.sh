#!/usr/bin/env bash
# Keep the original local Bitcoin command.
exec bash "$(dirname "$0")/local_relay.sh" btc
