#!/usr/bin/env bash
# Dev utilities.
#   ./run.sh setup                         # forge-std + node deps
#   ./run.sh build                         # forge build + typed ABIs for the TS client
#   ./run.sh deploy <rpc> [signer flags]   # Oracle impl + proxy via CREATE2
#   ./run.sh upgrade <rpc> [signer flags]  # new impl; prints Safe calldata (EXECUTE=true to call)
#
# <rpc> = an alias from foundry.toml [rpc_endpoints]: local, monad, monad_testnet, base, ...
# signer flags = how the broadcaster signs, e.g. --ledger | --account deployer | --trezor
#   (never a raw --private-key outside of anvil)
set -euo pipefail
cd "$(dirname "$0")"
[[ -f .env ]] && set -a && source .env && set +a

cmd="${1:-help}"; shift || true

case "$cmd" in
  setup)
    [[ -d lib/forge-std ]] || forge install foundry-rs/forge-std
    bun install
    ;;
  build)
    forge build
    bun run codegen
    ;;
  deploy)
    rpc="${1:?rpc alias required}"; shift
    : "${ADMIN:?set ADMIN (Safe / hardware wallet address)}" "${WORKER:?set WORKER (guard key address)}"
    forge script contracts/script/Deploy.s.sol --rpc-url "$rpc" --broadcast "$@"
    echo "→ put the proxy address into CONTRACT.ORACLE.ADDRESS (scripts/common/config/constants.ts)"
    ;;
  upgrade)
    rpc="${1:?rpc alias required}"; shift
    : "${PROXY:?set PROXY}"
    bun run validate-upgrades
    forge script contracts/script/Upgrade.s.sol --rpc-url "$rpc" --broadcast "$@"
    ;;
  *)
    sed -n '2,12p' "$0"
    ;;
esac
