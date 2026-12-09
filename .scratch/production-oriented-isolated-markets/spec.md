Status: ready-for-agent

# Production-Oriented Isolated Tokenized-Equity Markets

## Problem Statement

As a self-custody Borrower, I need to borrow native USDC against an Eligible Asset without exposing my position to unrelated assets, liquidity providers, or market failures. The current prototype is a single owner-funded lender with a shared collateral basket, shared debt, fixed simple interest, direct collateral seizure, mock-only assets, and owner-controlled risk decisions. Those boundaries do not represent the intended product and make it impossible to isolate asset-specific oracle, transferability, liquidity, or liquidation risk.

Liquidity Providers also lack a market-specific claim on supplied liquidity and earnings. Liquidators cannot acquire collateral through a bounded sale when a position becomes unsafe. Risk Governance cannot safely configure or pause markets through governed, timelocked controls. Asset Discovery is not clearly separated from on-chain approval, so finding an asset could be confused with making it eligible.

The application needs to become a production-oriented Base prototype while remaining explicit about its testnet and integration assumptions.

## Solution

Replace the single-pool mock-basket model with isolated lending markets. Each Isolated Market supports exactly one Eligible Asset and the Canonical Stablecoin, with its own collateral, liquidity, debt, interest-rate state, risk parameters, impairment state, and liquidation process.

Liquidity Providers supply native USDC to a specific market and receive a pro-rata claim on that market's assets and earnings. Borrowers deposit the market's Eligible Asset, borrow within the market's configured risk limits, monitor accrued debt and health, repay, and withdraw collateral when safe. Interest is determined from market utilization and captured in explicit rate snapshots rather than a protocol-wide fixed rate.

When a position is unsafe, a Liquidator acquires collateral through a bounded Dutch Auction rather than direct seizure. Oracle failures, transfer restrictions, and other unsafe conditions put the affected market into an Impaired Market state that restricts risk-increasing actions while preserving safe recovery paths. If liquidation cannot recover the debt, the protocol records Bad Debt explicitly.

Asset Discovery remains an off-chain input only. Risk Governance is the authority that approves an Eligible Asset, assigns its oracle and bounded market parameters, and controls governed or emergency actions through timelocked procedures.

## User Stories

1. As a Borrower, I want to see which Eligible Assets have approved Isolated Markets, so that I can choose collateral with known market parameters.
2. As a Borrower, I want to connect my self-custody wallet on Base, so that I can manage my positions without transferring custody of my Tokenized Equity.
3. As a Borrower, I want to deposit a market's Eligible Asset, so that I can use that asset as collateral for a Canonical Stablecoin loan.
4. As a Borrower, I want deposits to remain isolated to one market, so that another asset's oracle or liquidity failure cannot directly affect my collateral.
5. As a Borrower, I want to see the amount and current value of collateral held in each market, so that I understand the basis of my borrowing capacity.
6. As a Borrower, I want to borrow native USDC up to my effective initial borrowing LTV, calculated from the market liquidation threshold minus my safety margin, so that I can access liquidity while retaining my chosen buffer below the liquidation threshold.
7. As a Borrower, I want the borrowing rate and its inputs to be visible, so that I understand how utilization affects the cost of my loan.
8. As a Borrower, I want interest to accrue according to the market's rate snapshots, so that my debt reflects the market's actual utilization history.
9. As a Borrower, I want to repay all or part of my debt, so that I can reduce interest and restore borrowing capacity.
10. As a Borrower, I want repayments to be applied according to the market's debt accounting rules, so that principal, accrued interest, and any fees are unambiguous.
11. As a Borrower, I want to withdraw collateral when my remaining position remains safe, so that I can regain control of excess Tokenized Equity.
12. As a Borrower, I want unsafe withdrawals and new borrowing to be rejected, so that the protocol cannot silently create an undercollateralized position.
13. As a Borrower, I want to see my health, liquidation boundary, accrued debt, and available withdrawal amount, so that I can act before liquidation becomes necessary.
14. As a Borrower, I want an Impaired Market to communicate why borrowing or withdrawal is restricted, so that I can distinguish a market safety pause from a wallet or transaction error.
15. As a Borrower, I want repayment and other safe recovery actions to remain available during appropriate impairment states, so that I can reduce exposure even when collateral transfers are unavailable.
16. As a Liquidity Provider, I want to supply native USDC to one specific Isolated Market, so that my liquidity exposure is limited to that Eligible Asset and its borrowers.
17. As a Liquidity Provider, I want a transferable or otherwise account-based pro-rata claim on market assets and earnings, so that my share of the market is measurable.
18. As a Liquidity Provider, I want deposits and withdrawals to respect market liquidity and accounting constraints, so that one participant cannot withdraw more than the market can safely honor.
19. As a Liquidity Provider, I want utilization and rate changes to be visible, so that I can evaluate the return and risk of a market before supplying liquidity.
20. As a Liquidity Provider, I want losses and Bad Debt to be accounted for within the affected market, so that unrelated markets are not silently socialized.
21. As a Liquidator, I want to discover unsafe Borrower positions, so that I can participate in permitted liquidation opportunities.
22. As a Liquidator, I want to start or join a bounded Dutch Auction, so that liquidation price discovery is transparent and time-limited.
23. As a Liquidator, I want auction terms to define the starting price, price movement, duration, and maximum discount, so that liquidation cannot become an unbounded transfer of value.
24. As a Liquidator, I want to purchase only collateral offered by the affected market, so that liquidation remains isolated and auditable.
25. As a Liquidator, I want the Canonical Stablecoin payment and collateral transfer to settle atomically, so that I do not pay without receiving the auctioned collateral.
26. As a Liquidator, I want an auction to expire when it cannot complete within its bounds, so that stale liquidation opportunities do not remain open indefinitely.
27. As a Liquidator, I want the protocol to handle partial liquidation, so that only the amount needed to restore safety is sold when possible.
28. As a Liquidator, I want liquidation activity and outcomes to be observable, so that I can verify the debt reduction, collateral transfer, and any residual Bad Debt.
29. As Risk Governance, I want to approve an Eligible Asset only after Asset Discovery, token verification, oracle review, and parameter review, so that discovery alone never authorizes borrowing.
30. As Risk Governance, I want each approved asset to receive exactly one Isolated Market, so that collateral, debt, liquidity, and losses cannot cross market boundaries.
31. As Risk Governance, I want to configure the liquidation threshold LTV, interest, auction, oracle, and impairment parameters, so that every market has explicit risk limits while borrowers control their own safety margins.
32. As Risk Governance, I want parameter changes to be timelocked, so that Borrowers and Liquidity Providers have time to react to material changes.
33. As Risk Governance, I want governed emergency actions to pause unsafe market operations, so that known oracle or transfer failures do not increase exposure.
34. As Risk Governance, I want impairment to be recorded per market with a reason and recoverable state, so that emergency controls do not become an opaque global shutdown.
35. As Risk Governance, I want recovery actions to be constrained and auditable, so that emergency authority cannot arbitrarily remove user collateral or market liquidity.
36. As a protocol observer, I want Asset Discovery records to remain separate from on-chain eligibility, so that an off-chain listing cannot be mistaken for a governance approval.
37. As a protocol observer, I want market state, debt, liquidity, rate snapshots, auctions, impairment, and Bad Debt represented by events and views, so that integrations can reconstruct protocol state.
38. As a protocol observer, I want decimal and price-feed handling to be explicit for every market, so that displayed values match on-chain accounting.
39. As a Base testnet user, I want the prototype to identify mock or test-only integrations clearly, so that I do not mistake demonstration assets or controls for production infrastructure.
40. As a maintainer, I want the frontend to consume the market contracts' generated interfaces rather than duplicate lending logic, so that UI behavior remains aligned with on-chain rules.

## Implementation Decisions

- Replace the single `StonkLend` basket model with a protocol-level market registry and one market state per Eligible Asset.
- Model each Isolated Market with its own collateral token, Canonical Stablecoin accounting, oracle configuration, risk parameters, liquidity accounting, debt accounting, interest-rate model, impairment state, and auction state.
- Keep market isolation as an invariant: no collateral, debt, liquidity claim, interest accrual, liquidation proceeds, or Bad Debt may be shared across markets.
- Introduce a distinct Eligible Asset approval lifecycle. Asset Discovery may provide candidate metadata, but only Risk Governance can approve an asset and create its market.
- Replace owner-only controls with a governed, timelocked Risk Governance authority. Emergency actions must be bounded, market-scoped, and observable.
- Use a utilization-based interest-rate model with explicit rate snapshots. Accrual must be deterministic, use the market's configured precision and time basis, and checkpoint on state-changing debt or liquidity operations.
- Define market accounting for Liquidity Provider claims so supplied USDC, borrower debt, accrued earnings, withdrawals, and losses reconcile within each market.
- Preserve native USDC as the only borrowed and supplied asset in this prototype. The protocol does not support arbitrary debt assets.
- Replace direct collateral seizure with a bounded Dutch Auction. Auction parameters must cap duration and discount, define settlement conditions, support partial fills where safe, and prevent settlement after expiry or impairment rules disallow it.
- Introduce explicit market states for active, impaired, auction-restricted, and recovery conditions. Risk-increasing actions must be gated by state; safe repayment and governance-approved recovery actions may remain available.
- Define Bad Debt as a market-local accounting outcome when realized collateral recovery is insufficient. Bad Debt must not be hidden as a failed transfer or silently charged to another market.
- Normalize token and oracle decimals at the market boundary and expose unambiguous units in views and events.
- Emit events for asset approval, market creation, parameter scheduling and activation, liquidity changes, debt changes, impairment, auction lifecycle, settlement, and Bad Debt.
- Keep the frontend as a thin client of public market views and transaction interfaces. It must present market-specific collateral, debt, liquidity, rates, health, impairment, and auction information without implementing a second risk engine.
- Treat Coinbase-issued tokenized-equity API data as discovery metadata only. The prototype does not grant on-chain eligibility based on an API response.
- Retain testnet-only mock integrations only as fixtures or demonstrations; they must not define the production-oriented market interfaces or governance assumptions.

## Testing Decisions

- Test the highest stable seam: the public protocol and market interfaces through Foundry integration tests that exercise complete Borrower, Liquidity Provider, Liquidator, and Risk Governance flows.
- Tests must assert externally observable balances, claims, debt, rates, market state, emitted events, auction outcomes, and revert behavior. They must not assert private helper structure or implementation-specific storage layout unless storage compatibility is itself an explicit requirement.
- Verify isolation with at least two markets: deposits, liquidity, debt, rate accrual, impairment, liquidation, and Bad Debt in one market must not change the corresponding state in the other.
- Verify the eligibility lifecycle separately from Asset Discovery metadata, including rejection of unapproved assets and activation only through governed market creation.
- Verify utilization-based rate snapshots across supply, borrow, repay, withdrawal, and time progression, including rounding and decimal boundaries.
- Verify Borrower flows for deposit, borrowing at and above limits, partial and full repayment, safe withdrawal, unsafe withdrawal rejection, and impairment-aware recovery.
- Verify Liquidity Provider flows for supply, claim accounting, withdrawal limits, earnings, and market-local loss realization.
- Verify Dutch Auction flows for start, price progression, partial fill, full settlement, expiry, bounded discount, invalid buyer/payment, and atomic failure.
- Verify impaired-market behavior for stale or invalid oracle data, transfer restrictions, governance pauses, recovery, and actions that must remain available.
- Verify Bad Debt recording when auctions or collateral recovery cannot cover outstanding debt, including that the deficit remains local to the affected market.
- Reuse the current Foundry test style as prior art: scenario-based integration tests, explicit decimal assertions, time warps for interest, price-gap liquidation scenarios, paused-transfer scenarios, and fuzz tests for risk boundaries.
- Add frontend validation only at the user-visible integration boundary: market selection, formatted units, transaction submission, state refresh, error visibility, and auction/impairment status. Do not duplicate every contract invariant in TypeScript.
- Run the Solidity build and focused protocol tests first; run the frontend type/build check whenever the public contract interface or generated ABI changes.

## Out of Scope

- Production deployment, mainnet asset integrations, real-world legal or issuer compliance approval, and custody of user assets.
- Support for debt assets other than native USDC on Base.
- Cross-market borrowing, shared liquidity, shared collateral baskets, portfolio-margining, or cross-market loss socialization.
- Automated Asset Discovery ingestion as an eligibility authority.
- DEX routing, market making, or off-chain sale execution for auction buyers.
- Unbounded keeper privileges, instant direct seizure, or governance actions that bypass timelocks except for explicitly bounded emergency controls.
- Yield strategies for Liquidity Providers outside the isolated market's own borrower interest and loss accounting.
- Insurance funds, protocol-owned backstops, recapitalization policy, or a full Bad Debt resolution marketplace.
- A production-grade oracle network, tokenized-equity transfer restriction adapter, or issuer-specific compliance engine beyond the interfaces needed to model impairment.
- Reproducing the current mock-basket frontend as a compatibility layer once the new market interfaces are available.

## Further Notes

- This specification operationalizes ADR-0001 and intentionally supersedes the current owner-funded, shared-basket prototype.
- The glossary's terms are normative. In particular, use `Eligible Asset`, `Isolated Market`, `Canonical Stablecoin`, `Dutch Auction`, `Impaired Market`, `Bad Debt`, and `Risk Governance` in product and implementation language.
- The prototype should remain honest about testnet assumptions and should make unsafe or unavailable market conditions visible rather than presenting success-shaped fallbacks.
- The implementation may be delivered in vertical slices, but every slice must preserve market isolation and must not reintroduce a shared basket or direct seizure as an interim public contract.
