# 04: Add bounded Dutch Auction liquidation

**What to build:** Replace direct collateral seizure with a bounded Dutch Auction through which a Liquidator can repay an unsafe Borrower position and acquire collateral from the affected Isolated Market under transparent, capped, atomic rules.

**Blocked by:** 01: Establish one Isolated Market Borrower lifecycle; 03: Add Impaired Market states and safe recovery.

**Status:** ready-for-agent

- [ ] A Liquidator can identify an unsafe Borrower position using market views.
- [ ] An auction defines a bounded starting price, price movement, maximum discount, duration, and settlement conditions.
- [ ] Auctions support safe partial fills and complete settlement without exceeding the Borrower's eligible collateral or debt.
- [ ] Native USDC payment and collateral delivery settle atomically.
- [ ] Expired, invalid, over-discounted, or impairment-blocked auctions cannot settle.
- [ ] Auction lifecycle and settlement emit observable market-scoped events and views.
- [ ] The frontend exposes auction status, current terms, remaining collateral/debt, and actionable Liquidator controls.
- [ ] Foundry integration tests cover healthy-position rejection, auction progression, partial and full fills, expiry, bounds, atomic failure, and impairment interaction.
