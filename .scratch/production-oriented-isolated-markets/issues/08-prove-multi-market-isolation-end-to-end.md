# 08: Prove multi-market isolation end to end

**What to build:** Operate at least two Isolated Markets concurrently and prove that collateral, liquidity, debt, rate, impairment, auction, governance, and Bad Debt state remain independent while users can switch between markets in the frontend.

**Blocked by:** 02: Add Liquidity Provider claims and utilization-based rates; 03: Add Impaired Market states and safe recovery; 04: Add bounded Dutch Auction liquidation; 05: Account for Bad Debt and market recovery; 06: Add governed, timelocked risk controls; 07: Separate Asset Discovery from Eligibility.

**Status:** ready-for-agent

- [ ] Two or more approved Eligible Assets can operate in distinct Isolated Markets using the Canonical Stablecoin.
- [ ] Borrower collateral and debt are tracked only in the selected market.
- [ ] Liquidity Provider claims, utilization, rates, earnings, and withdrawals remain market-specific.
- [ ] Impairment, auctions, governance changes, and Bad Debt in one market do not alter another market's state.
- [ ] The frontend lets users select a market and never mixes balances, prices, health, or actions across markets.
- [ ] Public events and views are sufficient for an observer or integration to reconstruct each market independently.
- [ ] End-to-end Foundry and frontend checks cover concurrent operation, cross-market attack attempts, decimal differences, and recovery scenarios.
