# 06: Add governed, timelocked risk controls

**What to build:** Replace owner-only risk decisions with a governed, timelocked Risk Governance authority that can configure market parameters and perform bounded, market-scoped emergency actions with visible state transitions.

**Blocked by:** 01: Establish one Isolated Market Borrower lifecycle.

**Status:** ready-for-agent

- [ ] Risk Governance can schedule bounded changes to market risk, oracle, rate, auction, and impairment parameters.
- [ ] Scheduled changes cannot activate before the configured delay and are visible while pending.
- [ ] Governance actions are authorized, market-scoped, and emitted as observable events.
- [ ] Emergency actions can restrict unsafe operations without arbitrarily transferring user assets or market liquidity.
- [ ] Parameter validation prevents unsafe or nonsensical configurations.
- [ ] The frontend shows pending, active, and emergency governance state to affected users.
- [ ] Foundry integration tests cover authorization, timelock delay, cancellation or replacement, parameter bounds, emergency restrictions, and unaffected markets.
