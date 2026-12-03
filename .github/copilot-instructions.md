# Copilot instructions for stonk-lend


## Build, test, and run

Run Solidity commands from the repository root:

```bash
forge build
forge test
forge test --match-test testLiquidationAfterOvernightGap
forge test --match-path test/StonkLend.t.sol
```

Run the frontend commands from `frontend/`:

```bash
npm install
npm run build
npm run dev
```

For a local demo, start `anvil --chain-id 84532`, deploy with `forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --private-key <anvil-private-key> --broadcast`, then put the printed addresses plus `VITE_BASE_SEPOLIA_RPC_URL` in `frontend/.env` before starting Vite. Deployment and stress scripts are intended for test wallets and Base Sepolia only.

## Cross-layer workflow

When a Solidity ABI changes, run `forge build` and regenerate `frontend/src/abi.ts` with the repository's documented generator command:

```bash
python3 /tmp/gen_abi.py
```

The generator is intentionally kept outside the repository. Do not hand-edit generated ABI entries; update the contracts, rebuild, regenerate, and then run the frontend TypeScript/build check.

The frontend expects these environment variables: `VITE_BASE_SEPOLIA_RPC_URL`, `VITE_STONK_LEND_ADDRESS`, `VITE_STOCK_ADDRESS`, `VITE_USDC_ADDRESS`, and `VITE_FEED_ADDRESS`. `.env` is ignored and must contain only test deployment addresses.

## Agent skills

### Solidity

use ethskills skill always

### Issue tracker

Issues and specs are tracked as local Markdown files under `.scratch/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the default five-label vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

This is a single-context repository with a root `GLOSSARY.md` and `docs/adr/`. See `docs/agents/domain.md`.
