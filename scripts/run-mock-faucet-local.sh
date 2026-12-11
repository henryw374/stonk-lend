#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ANVIL_PORT="${ANVIL_PORT:-8545}"
RPC_URL="${RPC_URL:-http://127.0.0.1:$ANVIL_PORT}"
ANVIL_CHAIN_ID="${ANVIL_CHAIN_ID:-31337}"
DEPLOYER_PRIVATE_KEY="${DEPLOYER_PRIVATE_KEY:-0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80}"
GOVERNANCE_DELAY="${GOVERNANCE_DELAY:-0}"
ANVIL_LOG_DIR="${ANVIL_LOG_DIR:-$ROOT_DIR/.logs}"
ANVIL_LOG_FILE="${ANVIL_LOG_FILE:-$ANVIL_LOG_DIR/anvil-mock-faucet.log}"

mkdir -p "$(dirname "$ANVIL_LOG_FILE")"
: >"$ANVIL_LOG_FILE"
ANVIL_PID=""

cleanup() {
  if [[ -n "$ANVIL_PID" ]] && kill -0 "$ANVIL_PID" 2>/dev/null; then
    kill "$ANVIL_PID"
    wait "$ANVIL_PID" 2>/dev/null || true
  fi
  rm -rf "$ROOT_DIR/.playwright-mcp" "$ROOT_DIR/frontend/test-results"
}
trap cleanup EXIT INT TERM

for command in anvil cast forge npm; do
  command -v "$command" >/dev/null || {
    echo "Missing required command: $command" >&2
    exit 1
  }
done

if cast chain-id --rpc-url "$RPC_URL" >/dev/null 2>&1; then
  echo "Anvil RPC $RPC_URL is already in use. Stop the existing node or set ANVIL_PORT to a free port." >&2
  exit 1
fi

echo "Starting Anvil faucet chain on chain ID $ANVIL_CHAIN_ID..."
echo "Anvil logs: $ANVIL_LOG_FILE"
anvil \
  --port "$ANVIL_PORT" \
  --chain-id "$ANVIL_CHAIN_ID" \
  --disable-code-size-limit \
  -vvvv >"$ANVIL_LOG_FILE" 2>&1 &
ANVIL_PID=$!

for _ in {1..60}; do
  if cast chain-id --rpc-url "$RPC_URL" >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done
cast chain-id --rpc-url "$RPC_URL" >/dev/null || {
  echo "Anvil did not become ready. Output:" >&2
  cat "$ANVIL_LOG_FILE" >&2
  exit 1
}

echo "Deploying mock markets and public faucet..."
GOVERNANCE_DELAY="$GOVERNANCE_DELAY" \
FRONTEND_CHAIN_ID="$ANVIL_CHAIN_ID" \
FRONTEND_ENV_PATH="$ROOT_DIR/frontend/.env" \
FRONTEND_RPC_URL="$RPC_URL" \
forge script script/DeployBaseSepolia.s.sol \
  --rpc-url "$RPC_URL" \
  --private-key "$DEPLOYER_PRIVATE_KEY" \
  --broadcast

if [[ ! -d frontend/node_modules ]]; then
  echo "Installing frontend dependencies..."
  (cd frontend && npm install)
fi

echo "Faucet deployment is ready."
echo "Connect MetaMask on chain ID $ANVIL_CHAIN_ID; no test wallets are configured."
echo "Starting Vite; press Ctrl-C to stop the frontend and Anvil."
(cd frontend && npm run dev -- --host 127.0.0.1)
