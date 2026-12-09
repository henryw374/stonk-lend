#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 SYMBOL PRICE_USD" >&2
  echo "Example: $0 AAPL 175" >&2
  exit 2
fi

SYMBOL="$1"
PRICE_USD="$2"
RPC_URL="${RPC_URL:-http://127.0.0.1:8545}"
PRIVATE_KEY="${PRIVATE_KEY:-${DEPLOYER_PRIVATE_KEY:-0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80}}"
REGISTRY="${REGISTRY:-}"

if [[ -z "$REGISTRY" && -f frontend/.env ]]; then
  REGISTRY="$(sed -n 's/^VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS=//p' frontend/.env)"
fi
if [[ -z "$REGISTRY" ]]; then
  echo "Set REGISTRY or run the local deployment first so frontend/.env exists." >&2
  exit 1
fi

REGISTRY="$REGISTRY" forge script script/SetPrice.s.sol:SetPrice \
  --rpc-url "$RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --broadcast \
  --sig "run(string,uint256)" \
  "$SYMBOL" "$PRICE_USD"
