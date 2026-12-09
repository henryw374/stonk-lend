#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 SYMBOL" >&2
  echo "Example: $0 AAPL" >&2
  exit 2
fi

RPC_URL="${RPC_URL:-http://127.0.0.1:8545}"
REGISTRY="${REGISTRY:-}"
SYMBOL="$1"

if [[ -z "$REGISTRY" && -f frontend/.env ]]; then
  REGISTRY="$(sed -n 's/^VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS=//p' frontend/.env)"
fi
if [[ -z "$REGISTRY" ]]; then
  echo "Set REGISTRY or run the local deployment first so frontend/.env exists." >&2
  exit 1
fi

ASSET="$(node - "$SYMBOL" <<'NODE'
const fs = require("node:fs");

const requested = process.argv[2].toLowerCase().replace(/c$/, "");
const catalog = JSON.parse(fs.readFileSync("config/base-b20-catalog.json", "utf8"));
const entry = catalog.entries.find(({ symbol }) => symbol.toLowerCase().replace(/c$/, "") === requested);

if (!entry) {
  console.error(`Symbol not found in catalog: ${process.argv[2]}`);
  process.exit(1);
}

console.log(entry.asset);
NODE
)"

export MARKET="$(cast call "$REGISTRY" "marketOf(address)(address)" "$ASSET" --rpc-url "$RPC_URL")"

# echo "Symbol: $SYMBOL"
# echo "Asset:  $ASSET"
# echo "Market: $MARKET"
echo $MARKET
