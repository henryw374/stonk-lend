# stonk-lend

Stock-backed loans on Base

Deposit one governance-approved eligible asset as collateral, borrow
stablecoins from its isolated market, repay, withdraw. Built for Base's **Stocks Maxxing
Season**, **Programmable Stock Markets** track, suggested idea **3.3:
Stock-backed loans** — "Let eligible holders borrow stablecoins against
stock positions. Put cost, conservative limits, liquidation risk, and
repayment options on one screen. Model overnight price gaps and paused
collateral transfers, since stock markets aren't always liquid."

## Status

wip

## The exact market (what's real, what's mocked)

| Piece | In this scaffold | On Base mainnet it would be |
|---|---|---|
| Initial collateral | `MockStockToken` — "Mock Tokenized AAPL" (mAAPL), 18 decimals, owner-mintable, pausable. The deployment creates one approved isolated market. | Trusted tokenized stock tokens, each paired with a trusted Chainlink feed |
| Debt | `MockUSDC` — 6 decimals, owner-mintable | Real USDC on Base (contract address: _placeholder — verify on Basescan_) |
| Price | `MockPriceFeed` — Chainlink AggregatorV3-compatible, 8 decimals, owner-settable, starts at $250 | A real Chainlink price feed for the stock (address: _placeholder — verify on Basescan / Chainlink docs_) |
| Liquidation market | Bounded Dutch Auctions against unsafe positions; testnet-only mock integrations | A production Dutch Auction with issuer/compliance-aware collateral transfer |

Everything on-chain here is a mock, and the code is honest about it: the
contract never hard-codes a price — it only reads the injected feed.

## Parameters (conservative by design)

- **Max LTV: 50%** — the most you may borrow against your collateral.
- **Liquidation threshold: 65%** — a position becomes liquidatable when
  debt exceeds 65% of collateral value. The gap between 50% and 65% is the
  safety buffer: prices must fall ~23% before a max-LTV position is at risk.
- **Interest: 5% APR, simple**, accruing per second on outstanding debt.

## How it works

- `deposit(amount)`: lock the market's one governance-approved eligible asset.
- `borrow(amount)`: borrow USDC up to 50% of this market's collateral value.
  Reverts above max LTV, if the pool is short of USDC, or while a held
  collateral token is paused.
- `repay(amount)`: repay debt + accrued interest (interest first, then
  principal). Works even while transfers are paused — it only moves USDC.
- `withdraw(amount)`: take collateral back only if the remaining position stays
  above the liquidation threshold (health factor ≥ 1).
- `startAuction(borrower, collateralAmount)`: offer collateral from an unsafe
  position through a bounded Dutch Auction. `buyAuction(auctionId, amount)`
  pays native USDC atomically and receives the offered Eligible Asset at the
  current capped auction price. Auctions expire after their configured
  duration and cannot settle while the market is impaired. If all offered
  collateral is sold for less than the outstanding debt, or an auction expires
  with debt remaining, the shortfall is recorded as market-local Bad Debt and
  the market enters Recovery. `recoverBadDebt(amount)` accepts bounded USDC
  contributions; it never seizes borrower collateral or changes another
  market's LP claims.
- Views: `healthFactor(user)` (scaled 1e18; < 1e18 = liquidatable, infinite
  with no debt), `maxBorrowable(user)`, `collateralValue(user)`,
  `debtWithInterest(user)`, `liquidationPrice(user)`, and
  `getMarketPosition(user)`.
- Decimals: the market records its asset and oracle decimals; USDC is 6dp.
  Values are normalized internally to 8-decimal USD and returned in USDC units.

## Demo flow (for the video)

The exact market: **10 mAAPL at $250 = $2,500 collateral, max borrow
$1,250**. All on Base Sepolia, testnet only.

1. **Deposit** — deposit 10 mAAPL. Collateral value shows $2,500.
2. **Borrow** — borrow 500 USDC. Health factor ~3.25, liquidation price
   ~$76.92. (Borrowing the max, $1,250, puts the liquidation price at
   ~$192.31.)
3. **Repay** — repay the 500 USDC plus accrued interest (5% APR; e.g.
   ~$2.05 after 30 days). Or "Repay all".
4. **Withdraw** — withdraw the 10 mAAPL. Position closed.
5. **Stress scenario** — borrow the max $1,250, then run
   `script/Stress.s.sol` (or the frontend's "Simulate overnight gap −30%"
   button): price drops $250 → $175 and mAAPL transfers pause. Repayment
   remains available while collateral actions are blocked. Unpause with
   `script/Unstress.s.sol`.


## running locally 


```bash
anvil --chain-id 84532

forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 --broadcast

cd frontend

#setup .env with printed contract addresses e.g.
VITE_BASE_SEPOLIA_RPC_URL=http://127.0.0.1:8545
# The registry discovers every active market and powers the market selector.
VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS=0x...
# Legacy single-market fallback (optional when the registry is configured).
# VITE_STONK_LEND_ADDRESS=0x...
# VITE_STOCK_ADDRESS=0x...
# VITE_USDC_ADDRESS=0x...
# VITE_FEED_ADDRESS=0x...

npm run dev

```

## Deploy (Base Sepolia testnet only, chain id 84532)

```bash
export SEPOLIA_RPC_URL=... PRIVATE_KEY=...
forge script script/Deploy.s.sol --rpc-url $SEPOLIA_RPC_URL \
  --private-key $PRIVATE_KEY --broadcast --verify \
  --etherscan-api-key $BASESCAN_API_KEY
```

This deploys two isolated markets (mAAPL at $250 and mTSLA at $100), shared
mock USDC, and the `AssetDiscoveryRegistry`. It records discovery metadata,
approves both assets through Risk Governance, activates one market per asset,
funds each market with 100,000 mock USDC, and mints 10,000 units of each
collateral to the deployer. The frontend market selector reads the registry,
then scopes every position, liquidity, rate, impairment, auction, governance,
and recovery view/action to the selected market.
Record the deployed addresses in `frontend/.env` (see
`frontend/.env.example`), then `cd frontend && npm install && npm run dev`.
Use a fresh test-only wallet — never a mainnet key, never real funds.

Stress / unstress (as the mock owner, after deploy):

```bash
export FEED=0x... STOCK=0x...
forge script script/Stress.s.sol --rpc-url $SEPOLIA_RPC_URL \
  --private-key $PRIVATE_KEY --broadcast
forge script script/Unstress.s.sol --rpc-url $SEPOLIA_RPC_URL \
  --private-key $PRIVATE_KEY --broadcast
```

## Frontend

`frontend/` (TypeScript + viem, Vite) — one screen: market parameters,
your position (isolated market value, eligible asset balance, debt, interest
accrued, max borrowable, health-factor bar, liquidation price), the
deposit → borrow → repay → withdraw flow, and the
stress-scenario buttons. In dev mode it also exposes a local faucet for the
owner-mintable mock tokens. ABIs in
`src/abi.ts` and `src/assetDiscoveryRegistryAbi.ts` are generated from the compiled output
(`python3 /tmp/gen_abi.py` after `forge build`).

## Design decisions and limits

- **One isolated market.** The contract holds seeded USDC liquidity for exactly
  one approved eligible asset; no collateral or debt is shared across markets.
- **Simple interest, no compounding.** 5% APR, per-second accrual.
  Interest is checkpointed on every borrow/repay/liquidate.
- **Impaired markets are explicit.** Stale, invalid, or unavailable oracle
  data and paused collateral transfers put only the affected market into an
  observable impaired state with a reason. Deposit, borrow, and withdrawal
  stop while impaired; repayment remains available. Governance can recover a
  market only after its oracle and transfer conditions are healthy again.
- **Bad Debt is explicit and isolated.** Auction shortfalls reduce only the
  affected market's outstanding borrower debt and LP asset claims, emit a
  `BadDebtRecorded` event, and enter a bounded Recovery state. Recovery
  contributions restore that market's assets and claims one unit of USDC at a
  time; losses are never socialized across markets.
- **Discovery is not eligibility.** `AssetDiscoveryRegistry` stores candidate
  metadata submitted by any observer, but discovery grants no borrowing,
  liquidity, or collateral rights. Risk Governance must approve the candidate
  and activate exactly one matching isolated market. Revocation is observable
  and does not delete existing market positions.
- **Not audited; a portfolio project, not production code.** Owner trust
  assumptions: the owner funds the pool and owns the mocks (price + pause).
  On mainnet the price feed would be a real Chainlink feed and the token a
  real tokenized stock — neither is controlled by the protocol owner.
- **Liquidation is bounded.** Borrowing avoids a sale but adds debt and
  liquidation risk: a ~23% price
  fall liquidates a max-LTV position. Unsafe positions are resolved through
  bounded Dutch Auctions; a paused market blocks auction settlement while
  repayment remains available.

## Next steps

1. ~~`forge test`~~ — done, including auction settlement and impairment cases.
2. ~~Frontend~~ — done, `npm run build` passes.
3. Deploy to Base Sepolia, fill in `frontend/.env`, run the demo flow.
4. Push to GitHub, pin the repo, record the video demo, submit before
   12 Dec 2026.
