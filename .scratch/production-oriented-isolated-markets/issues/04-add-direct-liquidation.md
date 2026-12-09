# 04: Add direct liquidation

**What to build:** Let a Liquidator repay an unsafe Borrower position in full and receive all collateral from the affected Isolated Market atomically. The direct path avoids unnecessary sale price-discovery state.

**Blocked by:** 01: Establish one Isolated Market Borrower lifecycle; 03: Add Impaired Market states and safe recovery.

**Status:** done

- [x] A Liquidator can identify an unsafe Borrower position using market views.
- [x] The Liquidator must repay the full accrued debt; partial repayment cannot seize collateral.
- [x] Native USDC repayment and collateral delivery settle atomically.
- [x] Liquidation is rejected for healthy, empty, or transfer-impaired positions.
- [x] Liquidation emits an observable market-scoped event.
- [x] The frontend exposes a borrower-address input and direct Liquidator action.
- [x] Foundry integration tests cover healthy-position rejection, full repayment, insufficient repayment, and impairment interaction.
