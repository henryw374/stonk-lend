# StonkLend

StonkLend is a Base prototype (built for StocksMaxxing contest) for isolated, stock-backed lending.
Each market accepts one cataloged Base B20 collateral token, lends one canonical
stablecoin, and keeps collateral, debt, liquidity, risk parameters, impairment,
auctions, and bad debt separate from every other market.

This code has not been independently audited and must not be used with real funds.

## Architecture

### Market lifecycle

1. Governance records Coinbase Base B20 assets and respective Chainlink NAV feeds in
   `AssetDiscoveryRegistry`.
2. The catalog entry becomes automatically eligible.
3. Any user calls `activateMarket(asset)`, which deploys and attaches the
   deterministic market proxy in one transaction.
4. Risk Governance retains control of risk parameters, impairment/recovery,
   upgrades, and emergency revocation.

Catalog eligibility does not create a market or grant liquidity. A market is
usable only after a user activates it and a liquidity provider supplies USDC.

### Deterministic, upgradeable markets

`StonkLendFactory` deploys each market as an ERC1967 UUPS proxy with `CREATE2`.
The salt is:

```solidity
keccak256(abi.encode(asset, stablecoin))
```

The factory exposes:

- `predictMarketAddress(asset, stablecoin, oracle, registry)`
- `marketSalt(asset, stablecoin)`
- `marketOf(salt)`

The proxy address and market identity remain stable across implementation
upgrades. Risk Governance from the market's registry authorizes
`upgradeToAndCall`; proxy storage and user positions remain in place.

### Market risk model

| Parameter | Default |
|---|---:|
| Borrower safety margin | 15% (1,500 bps) |
| Liquidation threshold LTV | 65% |
| Interest | 5% simple APR |
| Price freshness limit | 72 hours |
| Auction duration | 1 day |
| Maximum auction discount | 10% |

Each borrower has a per-market safety margin, defaulting to 15%. Effective
initial borrowing LTV is the market liquidation threshold minus that margin.
The margin can be updated at any time, but the effective LTV must remain
strictly above 10%. Existing debt, health, withdrawals, and liquidation use
the liquidation threshold.

Values are normalized for the collateral token, oracle, and USDC decimals.
Coinbase B20 assets and Chainlink NAV feeds use their onchain decimals; native
Base USDC uses 6 decimals. The mock deployment retains 18-decimal stock tokens,
8-decimal feeds, and mock USDC for isolated unit/demo scenarios.

## Repository layout

```text
src/
  StonkLend.sol              UUPS market implementation
  StonkLendFactory.sol       CREATE2 proxy factory and address lookup
  AssetDiscoveryRegistry.sol catalog, eligibility, and activation
script/
  Deploy.s.sol               mock Base Sepolia deployment
  DeployBaseFork.s.sol       local Base Mainnet fork deployment
  Stress.s.sol               price-gap and collateral-pause scenario
  Unstress.s.sol             restore the demo scenario
scripts/
  fetch-coinbase-catalog.mjs live catalog fetch with JSON snapshot fallback
  find-fork-whales.mjs   find seed whales and record a fixed fork block
  seed-fork-wallet.mjs       seed non-deployer wallets on a local fork
config/
  base-b20-catalog.json      offline Base B20 and NAV-feed snapshot
test/
  *.t.sol                    Foundry unit and integration tests
frontend/
  src/                       Vite + TypeScript + viem demo UI
```

## Prerequisites

- Foundry
- Node.js and npm
- A Base Mainnet RPC URL for the fork
- Test-only Anvil wallets; never use a funded production key

Solidity commands run from the repository root. Frontend commands run from
`frontend/`.

## Build and test

```bash
forge build
forge test
```

Useful focused commands:

```bash
forge test --match-path test/StonkLend.t.sol
forge test --match-path test/StonkLendFactory.t.sol
forge test --match-test testMarketCanBeUpgradedByRiskGovernanceWithoutLosingState
```

## Change and validation workflow

Business requirements that change protocol behavior or user experience must be
recorded in the relevant ADR under `docs/adr/` and reflected in the glossary
when they introduce or redefine domain terminology. The implementation and
tests should be updated alongside the ADR so the decision, behavior, and
validation remain consistent.

For each code change, run the smallest checks that cover the affected layer:

- Solidity: `forge build --skip script` and the relevant `forge test` selector;
  run the full `forge test` suite when contract behavior or shared accounting
  changes.
- Frontend: `cd frontend && npm run build` and the relevant Playwright test;
  run `cd frontend && npm run test:e2e` for user-flow or cross-wallet changes.
- ABI changes: after the Solidity build, run `python3 /tmp/gen_abi.py`, then
  repeat the frontend build.
- Always run `git diff --check`. Remove `frontend/test-results` after
  Playwright runs.

## Run locally

> **Local fork software:** the local workflow forks Base Mainnet but runs only
> against the local Anvil chain. It uses real Base USDC, real cataloged B20
> contracts, and impersonated whales for test funding.

The local workflow forks Base Mainnet at the catalog's recorded `forkBlock` and
chain ID `31337`, deploys the
catalog-backed contracts, seeds two non-deployer Anvil wallets with native
USDC and selected B20 assets, writes `frontend/.env`, and starts Vite.

Run everything from the repository root:

```bash
./scripts/run-local.sh
```

The default test wallets are:

- Wallet B: `0x70997970C51812dc3A010C7d01b50e0d17dc79C8`
- Wallet C: `0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC`
- Wallet D: `0x90F79bf6EB2c4f870365E785982E1f101E93b906`
- Wallet E: `0x15d34AAf54267DB7D7c367839AAf71A00a2C6A65`

Wallets B and C are reserved for the Playwright flows. Wallets D and E are
seeded with separate stock holdings (`AMZNc`/`MSFTc` and `AMZNc`/`METAc`) for
manual testing without changing the markets used by the automated suite.

Refresh the fixed fork point and discover holders for all cataloged assets with:

```bash
BASE_MAINNET_RPC_URL=... node scripts/find-fork-whales.mjs
```

This writes the latest Base block and usable whale addresses into
`config/base-b20-catalog.json`. Run it deliberately when choosing a new local
fork point; `run-local.sh` then uses that recorded block and does not repeat
the slow discovery scan. The script accepts `SEED_STOCK_UNITS`,
`WHALE_LOOKBACK_BLOCKS`, and `WHALE_LOG_RANGE` for discovery tuning. The
wallet seeder still supports live discovery by omitting `DISCOVER_WHALES=0`.

The local script uses the checked-in catalog snapshot when the Coinbase API is
unavailable. Override `BASE_MAINNET_RPC_URL`, `BASE_FORK_BLOCK`, `FORK_RPC_URL`,
`DEPLOYER_PRIVATE_KEY`, `GOVERNANCE_DELAY`, `SEED_WALLET_B` through
`SEED_WALLET_E`, `SEED_SYMBOLS_B` through `SEED_SYMBOLS_E`, and the matching
`SEED_USDC_UNITS_*` or `SEED_STOCK_UNITS_*` variables before running it. Press
Ctrl-C to stop both Vite and Anvil. Connect a seeded non-deployer wallet in
MetaMask using chain ID `31337`; the deployer account is governance and should
not be used as a borrower or liquidity provider.

Base Sepolia remains available through the mock `Deploy.s.sol` path. Its
frontend can still be run separately with `cd frontend && npm run dev`.

For a production build:

```bash
npm run build
```

When Solidity ABIs change, rebuild and regenerate the frontend ABI files:

```bash
forge build
python3 /tmp/gen_abi.py
cd frontend
npm run build
```

The generator is intentionally kept outside the repository. Do not hand-edit
generated ABI entries.

## Demo flow

For the mAAPL market:

1. as wallet b, deposit AAPL in borrower view
2. as wallet c, lend against the AAPL collateral from lender view
3. Play around with changing safety margin as borrower to see how it affects LTV
4. change the price of AAPL by running `scripts/set-local-price.sh AAPL 175`
5. Run the stress scenario to model an overnight price gap and paused
   collateral transfers.

The market exposes views for collateral value, debt with interest, maximum
borrowable amount, health factor, liquidation price, market position, auction
state, impairment, and recovery state.

## Stress scenario (mock deployment)

`Stress.s.sol` and `Unstress.s.sol` target the mock `Deploy.s.sol` deployment,
not the real Base B20 contracts in the fork workflow. Run them against the
mock chain using the printed mAAPL feed and token addresses:

```bash
export MOCK_RPC_URL=...
export PRIVATE_KEY=...
export FEED=0x...
export STOCK=0x...

forge script script/Stress.s.sol \
  --rpc-url "$MOCK_RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --broadcast

forge script script/Unstress.s.sol \
  --rpc-url "$MOCK_RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --broadcast
```

`Stress.s.sol` changes the mAAPL price from $250 to $175 and pauses transfers.
Repayment remains available, while deposit, borrow, withdrawal, and auction
settlement are blocked as appropriate. `Unstress.s.sol` restores the price and
unpauses the token.

## Failure and recovery behavior

- **Impaired market:** stale or invalid oracle data, unavailable oracle data,
  or paused collateral transfers impair only the affected market.
- **Repayment:** remains available while collateral transfers are paused or the
  market is impaired.
- **Dutch auctions:** unsafe positions can be auctioned at a bounded,
  descending price. Auctions cannot settle after expiry or while settlement is
  blocked by impairment.
- **Bad debt:** auction shortfalls and expired-auction debt are recorded only
  for the affected market. The market enters Recovery, where bounded USDC
  contributions restore market-local claims.
- **Market isolation:** one market's risk, bad debt, recovery, or liquidity
  never changes another market's position.

## Unsafe position simulation

1. Ensure the market has USDC liquidity so the borrower receives actual debt rather than a pending borrow.
2. Deposit stock collateral and borrow near the effective borrow LTV. Defaults are:
   • Liquidation threshold: 65%
   • Safety margin: 15%
   • Effective borrow LTV: 50%
3. Lower the stock price below the liquidation price.

For example, if the stock starts at $250, borrowing at 50% LTV becomes unsafe below approximately:

$250 × 50% ÷ 65% = $192.31

Use:

scripts/set-local-price.sh AAPL 100

Check the position:

RPC_URL=http://127.0.0.1:8545
PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
MARKET=`scripts/get-market-address.sh AAPL`
echo $MARKET


cast call "$MARKET" \
  "getBorrowers()(address[])" \
  --rpc-url http://127.0.0.1:8545


cast call "$MARKET" \
  "healthFactor(address)(uint256)" "$BORROWER" \
  --rpc-url http://127.0.0.1:8545

BORROWER=0x70997970C51812dc3A010C7d01b50e0d17dc79C8  

cast call "$MARKET" \
  "liquidationPrice(address)(uint256)" "$BORROWER" \
  --rpc-url http://127.0.0.1:8545

WALLET_C_PK=0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a
WALLET_D_PK=0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6
WALLET_E_PK=0x47e179ec197488593b187f80a00eb0da91f1b9d0b13f8733639f19c30a34926a

A health factor below 1e18 is unsafe. Then start a liquidation auction:

LIQUIDATOR_PRIVATE_KEY=$WALLET_C_PK
echo $LIQUIDATOR_PRIVATE_KEY

cast call "$MARKET" \
  "getMarketPosition(address)(uint256,uint256,uint256,uint256,uint256,uint256,uint256)" \
  "$BORROWER" \
  --rpc-url "$RPC_URL"

  collateral is the first returned

COLLATERAL_AMOUNT=2500000000

cast send "$MARKET" \
"startAuction(address,uint256)(uint256)" \
"$BORROWER" "$COLLATERAL_AMOUNT" \
--rpc-url http://127.0.0.1:8545 \
--private-key "$LIQUIDATOR_PRIVATE_KEY"


Do not advance time past the stale threshold or pause collateral transfers for this scenario; either condition impairs the market and blocks auction creation/settlement.


## impaired market simulation

  For the local Base fork, simulate a stale-oracle impairment like this:

RPC_URL=http://127.0.0.1:8545
PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
MARKET=`scripts/get-market-address.sh AAPL`
echo $MARKET

Advance Anvil past the default 72-hour threshold:

cast rpc --rpc-url "$RPC_URL" evm_increaseTime 259201
cast rpc --rpc-url "$RPC_URL" evm_mine

Persist the impairment on the market:

cast send "$MARKET" "refreshMarketState()" \
  --rpc-url "$RPC_URL" \
  --private-key "$PRIVATE_KEY"

Verify it:

cast call "$MARKET" \
  "getMarketStatus()(uint8,uint8,bool,bool)" \
  --rpc-url "$RPC_URL"

Expected result is state 1 (Impaired) and reason 1 (StaleOracle).

To restore the market, reset the mock oracle price using:

scripts/set-local-price.sh AAPL 175

Then recover the market through the governance account:

cast send "$MARKET" "recoverMarket()" \
  --rpc-url "$RPC_URL" \
  --private-key "$PRIVATE_KEY"


For collateral-transfer impairment instead, pause the mock stock token, then call refreshMarketState(); the reason will be CollateralTransfersPaused.

