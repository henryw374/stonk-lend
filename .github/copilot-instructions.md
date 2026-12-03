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

For local development, fork Base Mainnet with `anvil --fork-url "$BASE_MAINNET_RPC_URL" --chain-id 31337`, deploy with `forge script script/DeployBaseFork.s.sol --rpc-url http://127.0.0.1:8545 --private-key <anvil-deployer-private-key> --broadcast`, then seed non-deployer wallets with `node scripts/seed-fork-wallet.mjs <wallet> TSLAc,AAPLc`. The deploy script writes `frontend/.env` with the local chain ID, RPC URL, and registry address. `Deploy.s.sol` remains the isolated mock/Base Sepolia path.

## Cross-layer workflow

When a Solidity ABI changes, run `forge build` and regenerate `frontend/src/abi.ts` with the repository's documented generator command:

```bash
python3 /tmp/gen_abi.py
```

The generator is intentionally kept outside the repository. Do not hand-edit generated ABI entries; update the contracts, rebuild, regenerate, and then run the frontend TypeScript/build check.

The frontend expects `VITE_CHAIN_ID` (default `8453`), `VITE_RPC_URL`, and `VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS`. It retains `VITE_BASE_SEPOLIA_RPC_URL` as a compatibility fallback. `.env` is ignored and must contain only test deployment addresses.

## Agent skills

### Solidity

use ethskills skill always

### Issue tracker

Issues and specs are tracked as local Markdown files under `.scratch/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the default five-label vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

This is a single-context repository with a root `GLOSSARY.md` and `docs/adr/`. See `docs/agents/domain.md`.
