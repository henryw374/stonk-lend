# StonkLend

StonkLend is a Base Sepolia prototype for isolated, stock-backed lending.
Each market accepts one approved collateral token, lends one canonical
stablecoin, and keeps collateral, debt, liquidity, risk parameters, impairment,
auctions, and bad debt separate from every other market.

> **Testnet software:** all deployed assets, feeds, and stablecoins in this
> repository are mocks. This code has not been independently audited and must not be used
> with real funds.

## Architecture

### Market lifecycle

1. An observer records an asset in `AssetDiscoveryRegistry`.
2. Risk Governance approves the asset and its oracle.
3. The governance delay expires.
4. `StonkLendFactory` deploys the market proxy.
5. Risk Governance activates the matching market in the registry.

Discovery does not grant collateral or borrowing rights. A market is usable
only after registry activation.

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
| Price freshness limit | 1 hour |
| Auction duration | 1 day |
| Maximum auction discount | 10% |

Values are normalized for the collateral token, oracle, and USDC decimals.
The mock stock uses 18 decimals, the mock price feed uses 8 decimals, and
mock USDC uses 6 decimals.

## Repository layout

```text
src/
  StonkLend.sol              UUPS market implementation
  StonkLendFactory.sol       CREATE2 proxy factory and address lookup
  AssetDiscoveryRegistry.sol discovery, approval, and activation
  MockStockToken.sol         pausable owner-mintable collateral
  MockPriceFeed.sol          owner-settable Chainlink-compatible feed
  MockUSDC.sol               owner-mintable 6-decimal stablecoin
script/
  Deploy.s.sol               local/Base Sepolia demo deployment
  Stress.s.sol               price-gap and collateral-pause scenario
  Unstress.s.sol             restore the demo scenario
test/
  *.t.sol                    Foundry unit and integration tests
frontend/
  src/                       Vite + TypeScript + viem demo UI
```

## Prerequisites

- Foundry
- Node.js and npm
- A test-only wallet for Base Sepolia or Anvil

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

Start a local Base-like chain:

```bash
anvil --chain-id 84532 --disable-code-size-limit
```

In another terminal, deploy the mocks, registry, deterministic market proxies,
and pending market approvals:

```bash

export OWNER_DEPLOYER=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
export GOVERNANCE_DELAY=0
forge script script/Deploy.s.sol \
  --rpc-url http://127.0.0.1:8545 \
  --private-key $OWNER_DEPLOYER \
  --disable-code-size-limit \
  --broadcast
```

With `GOVERNANCE_DELAY=0` (the default), this also executes the approvals,
activates both markets, and seeds demo liquidity. For a nonzero governance
delay, wait until the delay expires, export the addresses printed by the
deployment, and run:

```bash
export ASSET_DISCOVERY_REGISTRY=0x...
export STOCK=0x...
export SECOND_STOCK=0x...
export STONK_LEND=0x...
export SECOND_STONK_LEND=0x...
export USDC=0x...
forge script script/ActivateMarkets.s.sol \
  --rpc-url http://127.0.0.1:8545 \
  --private-key $OWNER_DEPLOYER \
  --disable-code-size-limit \
  --broadcast
```

The deployment script creates:

- mAAPL at an initial price of $250;
- mTSLA at an initial price of $100;
- mock USDC;
- the asset discovery registry;
- the deterministic market factory;
- one market approval for each mock stock;
- activated markets and 100,000 mock USDC of liquidity per market immediately
  when the governance delay is zero, or after `ActivateMarkets.s.sol` otherwise.

The script prints the registry, factory, implementation, proxy, token, and feed
addresses. Keep those addresses for the frontend configuration.

## Run the frontend

Create `frontend/.env` with the RPC URL and the registry address printed by
the deployment:

```dotenv
VITE_BASE_SEPOLIA_RPC_URL=http://127.0.0.1:8545
VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS=0x...
```

The frontend discovers active markets from the registry. 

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

## Stress scenario

Run these scripts after deployment, using the printed mAAPL feed and token
addresses:

```bash
export SEPOLIA_RPC_URL=...
export PRIVATE_KEY=...
export FEED=0x...
export STOCK=0x...

forge script script/Stress.s.sol \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --broadcast

forge script script/Unstress.s.sol \
  --rpc-url "$SEPOLIA_RPC_URL" \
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

- The mock owner controls token minting, token pausing, and oracle prices.
- The registry and upgrade authority are governance-controlled.
- The contracts are a portfolio/testnet prototype, not audited production
  lending infrastructure.
- Real tokenized stocks require issuer, compliance, transfer, custody, and
  oracle integrations that are not implemented here.
