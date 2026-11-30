# stonk-lend

Stock-backed loans on Base

Deposit one or more registered tokens as collateral, borrow
stablecoins against the combined basket, repay, withdraw. Built for Base's **Stocks Maxxing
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
| Initial collateral | `MockStockToken` — "Mock Tokenized AAPL" (mAAPL), 18 decimals, owner-mintable, pausable. The owner can register additional ERC-20/feed pairs. | Trusted tokenized stock tokens, each paired with a trusted Chainlink feed |
| Debt | `MockUSDC` — 6 decimals, owner-mintable | Real USDC on Base (contract address: _placeholder — verify on Basescan_) |
| Price | `MockPriceFeed` — Chainlink AggregatorV3-compatible, 8 decimals, owner-settable, starts at $250 | A real Chainlink price feed for the stock (address: _placeholder — verify on Basescan / Chainlink docs_) |
| Liquidation market | Liquidators are paid in mAAPL directly from the contract | Aerodrome (Base's main DEX) as the venue where liquidators sell seized collateral — the contract itself does not swap; that integration is out of scope for this scaffold |

Everything on-chain here is a mock, and the code is honest about it: the
contract never hard-codes a price — it only reads the injected feed.

## Parameters (conservative by design)

- **Max LTV: 50%** — the most you may borrow against your collateral.
- **Liquidation threshold: 65%** — a position becomes liquidatable when
  debt exceeds 65% of collateral value. The gap between 50% and 65% is the
  safety buffer: prices must fall ~23% before a max-LTV position is at risk.
- **Interest: 5% APR, simple**, accruing per second on outstanding debt.
- **Liquidation bonus: 5%** — liquidators receive collateral at a 5%
  discount to the feed price.

## How it works

- `deposit(token, amount)`: lock any owner-registered collateral token in the
  contract. Every token has its own trusted price feed and one-hour freshness
  window. The original `deposit(amount)` overload still deposits mAAPL.
- `borrow(amount)`: borrow USDC up to 50% of the combined basket value.
  Reverts above max LTV, if the pool is short of USDC, or while a held
  collateral token is paused.
- `repay(amount)`: repay debt + accrued interest (interest first, then
  principal). Works even while transfers are paused — it only moves USDC.
- `withdraw(token, amount)`: take one registered collateral token back, only if
  the remaining basket stays above the liquidation threshold (health factor ≥ 1).
- `liquidate(user, repayAmount)`: anyone may repay part of an unhealthy
  user's shared debt and receive the basket's collateral pro rata at the 5%
  discount. Reverts if the position is healthy, a feed is stale, or while a
  held collateral token is paused.
- Views: `healthFactor(user)` (scaled 1e18; < 1e18 = liquidatable, infinite
  with no debt), `maxBorrowable(user)`, `collateralValue(user)`,
  `debtWithInterest(user)`, `liquidationPrice(user)` (the stock price at
  which the position becomes liquidatable), `getPosition(user)`.
- Decimals: each registered token and feed supplies its own decimals; USDC is
  6dp. Values are normalized internally to 8-decimal USD and returned in
  USDC units. `testDecimalMath` and `testBasketAggregatesRegisteredCollateral`
  cover the conversions and combined valuation.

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
   button): price drops $250 → $175 and mAAPL transfers pause. Health
   factor falls to 0.91 — liquidatable — but `liquidate()` reverts while
   paused. Unpause (frontend button or `script/Unstress.s.sol`) and the
   same liquidation succeeds: the liquidator repays 500 USDC and receives
   exactly 3 mAAPL (500 / 175 × 1.05).


## running locally 


```bash
anvil --chain-id 84532

forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 --broadcast

cd frontend

#setup .env with printed contract addresses e.g.
VITE_BASE_SEPOLIA_RPC_URL=http://127.0.0.1:8545
# Deployed contract addresses from `forge script ... --broadcast` output.
VITE_STONK_LEND_ADDRESS=0xCf7Ed3AccA5a467e9e704C703E8D87F634fB0Fc9
VITE_STOCK_ADDRESS=0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512
VITE_USDC_ADDRESS=0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0
VITE_FEED_ADDRESS=0x5FbDB2315678afecb367f032d93F642f64180aa3

npm run dev

```

## Deploy (Base Sepolia testnet only, chain id 84532)

```bash
export SEPOLIA_RPC_URL=... PRIVATE_KEY=...
forge script script/Deploy.s.sol --rpc-url $SEPOLIA_RPC_URL \
  --private-key $PRIVATE_KEY --broadcast --verify \
  --etherscan-api-key $BASESCAN_API_KEY
```

This deploys the price feed ($250), mAAPL, mock USDC and StonkLend, funds
the pool with 100,000 mock USDC and mints 10,000 mAAPL to the deployer.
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
your position (basket value, mAAPL balance, debt, interest accrued, max
borrowable, health-factor bar, liquidation price), the token-address based
deposit → borrow → repay → withdraw flow, a liquidate form, and the
stress-scenario buttons. In dev mode it also exposes a local faucet for the
owner-mintable mock tokens. ABIs in
`src/abi.ts` are generated from the compiled output
(`python3 /tmp/gen_abi.py` after `forge build`).

## Design decisions and limits

- **Single-pool lender.** The contract itself holds the USDC and lends
  from it; there is no depositor yield, no borrow cap per user beyond LTV,
  and no oracle staleness check (the mock feed's timestamp is set by its
  owner; a production feed would need one).
- **Simple interest, no compounding.** 5% APR, per-second accrual.
  Interest is checkpointed on every borrow/repay/liquidate.
- **Partial liquidations only, capped by collateral.** A liquidator may
  repay any amount up to the full debt; the seized collateral can never
  exceed what the borrower holds.
- **Paused = frozen.** When the collateral token pauses, deposit, borrow,
  withdraw and liquidate all stop. Repay still works. This models a market
  halt honestly rather than pretending liquidations always clear.
- **Registered collateral basket, one debt asset.** The owner maintains the
  trusted token/feed registry. A user has one shared debt balance across all
  held collateral, and liquidations seize the basket pro rata.
- **Not audited; a portfolio project, not production code.** Owner trust
  assumptions: the owner funds the pool and owns the mocks (price + pause).
  On mainnet the price feed would be a real Chainlink feed and the token a
  real tokenized stock — neither is controlled by the protocol owner.
- Borrowing avoids a sale but adds debt and liquidation risk: a ~23% price
  fall liquidates a max-LTV position, and a paused market can delay
  liquidation while the position keeps losing value.

## Next steps

1. ~~`forge test`~~ — done, 13 passed.
2. ~~Frontend~~ — done, `npm run build` passes.
3. Deploy to Base Sepolia, fill in `frontend/.env`, run the demo flow.
4. Push to GitHub, pin the repo, record the video demo, submit before
   12 Dec 2026.
