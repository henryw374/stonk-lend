# 05: Account for Bad Debt and market recovery

**What to build:** Record debt that remains after liquidation recovery as market-local Bad Debt, expose its impact to Liquidity Providers and Risk Governance, and provide constrained recovery states without socializing losses across Isolated Markets.

**Blocked by:** 02: Add Liquidity Provider claims and utilization-based rates; 03: Add Impaired Market states and safe recovery; 04: Add bounded Dutch Auction liquidation.

**Status:** ready-for-agent

- [ ] An unsuccessful or insufficient auction records residual Bad Debt explicitly in the affected market.
- [ ] Bad Debt is included in market accounting and cannot alter unrelated markets' collateral, liquidity, debt, or claims.
- [ ] Market views and events expose the amount, origin, and state of Bad Debt.
- [ ] Liquidity Provider claims reflect the defined market-local loss treatment without hidden balance changes.
- [ ] The market enters an appropriate recovery state and gates actions according to the recovery policy.
- [ ] Recovery actions are bounded, auditable, and cannot arbitrarily remove Borrower collateral or Liquidity Provider claims.
- [ ] The frontend distinguishes ordinary liquidation loss, Bad Debt, and active recovery status.
- [ ] Foundry integration tests cover auction shortfall, market-local accounting, unaffected markets, recovery transitions, and rounding.
