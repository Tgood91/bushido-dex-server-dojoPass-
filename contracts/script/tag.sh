#!/usr/bin/env bash
# Deploy tag: after every contract deploy, send one 0-value transaction from the deployer to itself
# whose input data is "Welcome Bushido GANG, TGFL" in UTF-8. Explorers show it under
# Input Data -> View Input As UTF-8.
#
# Usage: RPC=<rpc url> contracts/script/tag.sh <signer flags for cast send, e.g. --ledger or --account name>
# Prints the transaction hash and the decoded message. Record the hash in the deployment JSON as "messageTx".
set -euo pipefail
: "${RPC:?set RPC to the chain RPC url}"
TAG_UTF8="Welcome Bushido GANG, TGFL"
TAG_HEX=0x57656c636f6d65204275736869646f2047414e472c205447464c
[ "$(cast to-utf8 "$TAG_HEX")" = "$TAG_UTF8" ] || { echo "tag hex does not decode to the message" >&2; exit 1; }
ME=$(cast wallet address "$@")
TX=$(cast send "$ME" "$TAG_HEX" --value 0 --rpc-url "$RPC" "$@" | awk '$1 == "transactionHash" { print $2 }')
[ -n "$TX" ] || { echo "tag transaction failed" >&2; exit 1; }
INPUT=$(cast tx "$TX" input --rpc-url "$RPC")
echo "messageTx $TX"
echo "reads: $(cast to-utf8 "$INPUT")"
