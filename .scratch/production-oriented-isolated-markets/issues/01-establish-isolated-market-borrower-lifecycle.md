# 01: Establish one Isolated Market Borrower lifecycle

**What to build:** Replace the shared basket lending flow with one complete Isolated Market for one governance-approved Eligible Asset and the Canonical Stablecoin. A Borrower must be able to deposit collateral, borrow, repay, withdraw while safe, and inspect market-specific debt and health through the frontend.

**Blocked by:** None (can start immediately).

**Status:** ready-for-agent

- [ ] One Isolated Market has one Eligible Asset, one Canonical Stablecoin, market-specific collateral, debt, oracle, and bounded risk parameters.
- [ ] A Borrower can deposit collateral, borrow within the market limit, repay partially or fully, and withdraw only when the position remains safe.
- [ ] Market views expose collateral value, debt, interest, health, borrowing capacity, and relevant risk parameters in unambiguous units.
- [ ] The shared basket, shared debt, and owner-funded public lending flow are no longer the active public model.
- [ ] The frontend supports the complete Borrower lifecycle against the market interface and displays transaction errors visibly.
- [ ] Foundry integration tests cover the complete lifecycle, decimal handling, boundary reverts, and time-based interest behavior at the public protocol seam.
