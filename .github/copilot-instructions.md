# Copilot instructions for stonk-lend

## Repository shape

This is a Base , stock-backed lending app:

- `src/` contains the Solidity contracts. `StonkLend` is a single-pool lender: it holds USDC supplied by the owner, accepts one collateral token, reads one injected Chainlink-compatible price feed, and tracks each user's collateral, principal, and checkpointed simple interest.
- `test/StonkLend.t.sol` is the behavioral specification for the lending flows, decimal conversions, interest, LTV/health-factor rules, liquidation, and paused collateral transfers.
- `script/Deploy.s.sol` deploys and seeds the mock feed, stock token, USDC, and lending pool. `script/Stress.s.sol` and `script/Unstress.s.sol` drive the overnight-gap/paused-transfer demo.
- `frontend/` is a Vite + TypeScript + viem single-page UI for Base Sepolia. It reads the deployed contracts and submits wallet transactions; it does not contain a second lending implementation.
- `lib/` contains vendored Foundry/OpenZeppelin dependencies. Treat it as dependency code, not as the application to modify.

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

## Contract conventions and invariants

- Preserve the unit boundaries: collateral uses 18 decimals, USDC uses 6, and the price feed uses 8. `collateralValue` returns USDC units; prices and `liquidationPrice` return feed units; health factors are scaled by `1e18`.
- Keep the risk parameters and their meaning aligned: max LTV is 50%, liquidation threshold is 65%, liquidation bonus is 5%, and interest is simple 5% APR accrued per second over `365 days`.
- Interest is checkpointed by `_accrue` on state-changing debt operations. Read functions include pending interest, so tests should account for `vm.warp` and integer-flooring.
- A paused collateral token freezes `deposit`, `borrow`, `withdraw`, and `liquidate`; `repay` remains available because it only transfers USDC. This is an intentional modeled market-halt risk.
- Liquidation is partial, pays accrued interest before principal, and transfers collateral directly to the liquidator. The contract does not swap seized stock on a DEX.
- The mock contracts are owner-controlled: the stock and USDC are mintable, the stock is pausable, and the price feed is owner-settable. Never treat these mocks as production oracle/token integrations.
- Prefer the existing custom errors and `SafeERC20` patterns when changing `StonkLend`; preserve the non-reentrancy boundary around token-moving actions.

## Frontend conventions

Use viem clients already established in `frontend/src/main.ts`: public reads use the configured RPC transport, wallet writes use the injected provider, and token approvals are checked before `deposit`, `repay`, or `liquidate`.

Amounts must be parsed and displayed with the contract's decimals: `parseEther`/`formatEther` for mAAPL and `parseUnits`/`formatUnits(..., 6)` for USDC. Keep wallet errors visible in the existing transaction/status elements rather than silently swallowing them.
