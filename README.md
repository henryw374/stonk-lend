# StonkLend

StonkLend is a Base prototype for isolated, stock-backed lending.
Each market accepts one cataloged Base B20 collateral token, lends one canonical
stablecoin, and keeps collateral, debt, liquidity, risk parameters, impairment,
auctions, and bad debt separate from every other market.

> **Local fork software:** the local workflow forks Base Mainnet but runs only
> against the local Anvil chain. It uses real Base USDC, real cataloged B20
> contracts, and impersonated whales for test funding. This code has not been
> independently audited and must not be used with real funds.

## Architecture

### Market lifecycle

1. Governance records a Coinbase Base B20 asset and its Chainlink NAV feed in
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
| Maximum LTV | 50% |
| Liquidation threshold | 65% |
| Interest | 5% simple APR |
| Price freshness limit | 72 hours |
| Auction duration | 1 day |
| Maximum auction discount | 10% |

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
  MockStockToken.sol         pausable owner-mintable collateral
  MockPriceFeed.sol          owner-settable Chainlink-compatible feed
  MockUSDC.sol               owner-mintable 6-decimal stablecoin
script/
  Deploy.s.sol               mock Base Sepolia deployment
  DeployBaseFork.s.sol       local Base Mainnet fork deployment
  Stress.s.sol               price-gap and collateral-pause scenario
  Unstress.s.sol             restore the demo scenario
scripts/
  fetch-coinbase-catalog.mjs live catalog fetch with JSON snapshot fallback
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

## Run locally with Anvil

The local workflow is a fork of Base Mainnet, not a standalone mock chain.
Anvil preserves the deployed Base USDC, Coinbase B20 token contracts, and
Chainlink NAV feeds while allowing test-only impersonation and account funding.

1. Fetch or refresh the catalog snapshot when online. The checked-in snapshot
   is used automatically when the API is unavailable:

   ```bash
   node scripts/fetch-coinbase-catalog.mjs
   ```

2. Start Anvil with Base Mainnet as its upstream fork. Keep this terminal
   running:

   ```bash
   export BASE_MAINNET_RPC_URL=https://mainnet.base.org
   anvil \
     --fork-url "$BASE_MAINNET_RPC_URL" \
     --chain-id 31337 \
     --disable-code-size-limit
   ```

3. In another terminal, deploy the registry and factory using the catalog
   snapshot. The default Anvil account is the deployer/governance account.
   No markets are activated by default; users activate them permissionlessly.

   ```bash
   export FORK_RPC_URL=http://127.0.0.1:8545
   export DEPLOYER_PRIVATE_KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
   export GOVERNANCE_DELAY=0
   # Optional: export ACTIVATE_SYMBOLS=TSLAc,AAPLc

   forge script script/DeployBaseFork.s.sol \
     --rpc-url "$FORK_RPC_URL" \
     --private-key "$DEPLOYER_PRIVATE_KEY" \
     --broadcast
   ```

   `DeployBaseFork.s.sol` deploys the implementation, deterministic factory,
   and registry, then records every catalog entry with its Chainlink NAV feed.
   It also writes `frontend/.env` with `VITE_CHAIN_ID=31337`,
   `VITE_RPC_URL`, and the deployed registry address. If `ACTIVATE_SYMBOLS`
   is unset, all markets remain eligible but inactive. Override
   `FRONTEND_ENV_PATH` or `FRONTEND_RPC_URL` when needed.

4. Seed non-deployer Anvil wallets with ETH for gas, native Base USDC, and
   selected real B20 tokens. The seeder impersonates a suitable Base holder
   or pool and transfers tokens to the target wallet; it does not use the
   deployer as the test user.

   ```bash
   export WALLET_B=0x70997970C51812dc3A010C7d01b50e0d17dc79C8
   export WALLET_C=0x3C44CdDdB6a900fa2b585dd299e03d12FA4293BC

   SEED_USDC_UNITS=50000 SEED_STOCK_UNITS=25 \
     node scripts/seed-fork-wallet.mjs "$WALLET_B" TSLAc,AAPLc

   SEED_USDC_UNITS=25000 SEED_STOCK_UNITS=10 \
     node scripts/seed-fork-wallet.mjs "$WALLET_C" NVDAc,GOOGLc
   ```

   Omit the symbol list or pass `ALL` only when intentionally seeding the
   whole catalog. Override `RPC_URL`, `SEED_USDC_UNITS`, `SEED_STOCK_UNITS`,
   `CATALOG_PATH`, or `SEED_WALLET` as needed. Repeat the command for each
   independent test wallet.

5. Configure the frontend against the local fork and the deployed registry:

   ```dotenv
   VITE_CHAIN_ID=31337
   VITE_RPC_URL=http://127.0.0.1:8545
   VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS=0x...
   ```

   Connect the seeded non-deployer wallets. They can browse the catalog,
   activate a held B20 market in one transaction, supply USDC, and use the
   isolated market. The deployer is governance and should not be used as the
   borrower or liquidity-provider test account.

   Anvil pks

Deployer

(0) 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

Wallet B

(1) 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d

Wallet C

(2) 0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a

## Run the frontend

Create `frontend/.env` with the target chain, RPC URL, and registry address
printed by the deployment. For the local Base Mainnet fork:

```dotenv
VITE_CHAIN_ID=31337
VITE_RPC_URL=http://127.0.0.1:8545
VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS=0x...
```

The frontend discovers the full catalog from the registry, scans the connected
wallet's USDC and B20 balances, and exposes permissionless activation for
eligible assets. Base Sepolia remains available only through the mock
`Deploy.s.sol` path by setting `VITE_CHAIN_ID=84532` and its local RPC URL.

Start the app:

```bash
cd frontend
npm install
npm run dev
```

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

1. Deposit 10 mAAPL at $250, worth $2,500.
2. Borrow up to $1,250 USDC; the demo normally borrows $500.
3. Repay principal and accrued simple interest.
4. Withdraw collateral after the position is safe or fully repaid.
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

## Important limitations

- The mock deployment owner controls mock token minting, token pausing, and
  mock oracle prices; the Base fork uses the real token/feed behavior.
- The registry and upgrade authority are governance-controlled, while market
  activation is permissionless for cataloged assets.
- The contracts are a portfolio/testnet prototype, not audited production
  lending infrastructure.
- Real tokenized stocks still require issuer, compliance, transfer, custody,
  and oracle due diligence before any production use.
