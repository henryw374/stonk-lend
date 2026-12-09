#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

BASE_MAINNET_RPC_URL="${BASE_MAINNET_RPC_URL:-https://mainnet.base.org}"
CATALOG_PATH="${CATALOG_PATH:-config/base-b20-catalog.json}"
BASE_FORK_BLOCK="${BASE_FORK_BLOCK:-}"
if [[ -z "$BASE_FORK_BLOCK" ]]; then
  BASE_FORK_BLOCK="$(CATALOG_PATH="$CATALOG_PATH" node -e 'const fs=require("fs"); const c=JSON.parse(fs.readFileSync(process.env.CATALOG_PATH, "utf8")); if (!c.forkBlock) process.exit(1); process.stdout.write(String(c.forkBlock));')" || {
    echo "Catalog $CATALOG_PATH has no forkBlock. Run scripts/find-fork-whales.mjs first or set BASE_FORK_BLOCK." >&2
    exit 1
  }
fi
ANVIL_PORT="${ANVIL_PORT:-8545}"
FORK_RPC_URL="${FORK_RPC_URL:-http://127.0.0.1:$ANVIL_PORT}"
DEPLOYER_PRIVATE_KEY="${DEPLOYER_PRIVATE_KEY:-0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80}"
GOVERNANCE_DELAY="${GOVERNANCE_DELAY:-0}"
MOCK_ORACLES="${MOCK_ORACLES:-1}"
ANVIL_CHAIN_ID="${ANVIL_CHAIN_ID:-31337}"
SEED_WALLET_B="${SEED_WALLET_B:-0x70997970C51812dc3A010C7d01b50e0d17dc79C8}"
SEED_WALLET_C="${SEED_WALLET_C:-0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC}"
SEED_WALLET_D="${SEED_WALLET_D:-0x90F79bf6EB2c4f870365E785982E1f101E93b906}"
SEED_WALLET_E="${SEED_WALLET_E:-0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65}"
SEED_SYMBOLS_B="${SEED_SYMBOLS_B:-TSLAc,AAPLc}"
SEED_SYMBOLS_C="${SEED_SYMBOLS_C:-NVDAc,GOOGLc}"
SEED_SYMBOLS_D="${SEED_SYMBOLS_D:-AMZNc,MSFTc}"
SEED_SYMBOLS_E="${SEED_SYMBOLS_E:-AMZNc,METAc}"
ANVIL_LOG_DIR="${ANVIL_LOG_DIR:-$ROOT_DIR/.logs}"
ANVIL_LOG_FILE="${ANVIL_LOG_FILE:-$ANVIL_LOG_DIR/anvil.log}"
mkdir -p "$(dirname "$ANVIL_LOG_FILE")"
ANVIL_LOG="$ANVIL_LOG_FILE"
: >"$ANVIL_LOG"
ANVIL_PID=""
export BASE_MAINNET_RPC_URL

cleanup() {
  if [[ -n "$ANVIL_PID" ]] && kill -0 "$ANVIL_PID" 2>/dev/null; then
    kill "$ANVIL_PID"
    wait "$ANVIL_PID" 2>/dev/null || true
  fi
  rm -rf "$ROOT_DIR/.playwright-mcp" "$ROOT_DIR/frontend/test-results"
}
trap cleanup EXIT INT TERM

for command in anvil cast forge node npm; do
  command -v "$command" >/dev/null || {
    echo "Missing required command: $command" >&2
    exit 1
  }
done

echo "Starting Anvil Base Mainnet fork on chain ID $ANVIL_CHAIN_ID..."
echo "Anvil logs: $ANVIL_LOG"
if cast chain-id --rpc-url "$FORK_RPC_URL" >/dev/null 2>&1; then
  echo "Anvil RPC $FORK_RPC_URL is already in use. Stop the existing node or set ANVIL_PORT to a free port." >&2
  exit 1
fi
anvil \
  --fork-url "$BASE_MAINNET_RPC_URL" \
  --fork-block-number "$BASE_FORK_BLOCK" \
  --port "$ANVIL_PORT" \
  --chain-id "$ANVIL_CHAIN_ID" \
  --disable-code-size-limit \
  -vvvv >"$ANVIL_LOG" 2>&1 &
ANVIL_PID=$!
sleep 0.25
if ! kill -0 "$ANVIL_PID" 2>/dev/null; then
  echo "Anvil failed to start. Output:" >&2
  cat "$ANVIL_LOG" >&2
  exit 1
fi

for _ in {1..60}; do
  if cast chain-id --rpc-url "$FORK_RPC_URL" >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done
cast chain-id --rpc-url "$FORK_RPC_URL" >/dev/null || {
  echo "Anvil did not become ready. Output:" >&2
  cat "$ANVIL_LOG" >&2
  exit 1
}

echo "Refreshing the Coinbase catalog snapshot..."
CATALOG_PATH="$CATALOG_PATH" node scripts/fetch-coinbase-catalog.mjs

echo "Deploying registry, factory, and implementation..."
GOVERNANCE_DELAY="$GOVERNANCE_DELAY" \
  MOCK_ORACLES="$MOCK_ORACLES" \
  CATALOG_PATH="$CATALOG_PATH" \
  forge script script/DeployBaseFork.s.sol \
    --rpc-url "$FORK_RPC_URL" \
    --private-key "$DEPLOYER_PRIVATE_KEY" \
    --broadcast

echo "Seeding wallet B with USDC and B20 assets..."
RPC_URL="$FORK_RPC_URL" \
  DISCOVER_WHALES=0 \
  SEED_USDC_UNITS="${SEED_USDC_UNITS_B:-50000}" \
  SEED_STOCK_UNITS="${SEED_STOCK_UNITS_B:-25}" \
  node scripts/seed-fork-wallet.mjs "$SEED_WALLET_B" "$SEED_SYMBOLS_B"

echo "Seeding wallet C with USDC and B20 assets..."
RPC_URL="$FORK_RPC_URL" \
  DISCOVER_WHALES=0 \
  SEED_USDC_UNITS="${SEED_USDC_UNITS_C:-25000}" \
  SEED_STOCK_UNITS="${SEED_STOCK_UNITS_C:-10}" \
  node scripts/seed-fork-wallet.mjs "$SEED_WALLET_C" "$SEED_SYMBOLS_C"

echo "Seeding wallet D with USDC and B20 assets..."
RPC_URL="$FORK_RPC_URL" \
  DISCOVER_WHALES=0 \
  SEED_USDC_UNITS="${SEED_USDC_UNITS_D:-25000}" \
  SEED_STOCK_UNITS="${SEED_STOCK_UNITS_D:-10}" \
  node scripts/seed-fork-wallet.mjs "$SEED_WALLET_D" "$SEED_SYMBOLS_D"

echo "Seeding wallet E with USDC and B20 assets..."
RPC_URL="$FORK_RPC_URL" \
  DISCOVER_WHALES=0 \
  SEED_USDC_UNITS="${SEED_USDC_UNITS_E:-25000}" \
  SEED_STOCK_UNITS="${SEED_STOCK_UNITS_E:-10}" \
  node scripts/seed-fork-wallet.mjs "$SEED_WALLET_E" "$SEED_SYMBOLS_E"

if [[ ! -d frontend/node_modules ]]; then
  echo "Installing frontend dependencies..."
  (cd frontend && npm install)
fi

echo "Frontend environment written to frontend/.env."
echo "Connect wallets B, C, D, or E in MetaMask on chain ID $ANVIL_CHAIN_ID."
echo "Starting Vite; press Ctrl-C to stop the frontend and Anvil."
(cd frontend && npm run dev -- --host 127.0.0.1)
