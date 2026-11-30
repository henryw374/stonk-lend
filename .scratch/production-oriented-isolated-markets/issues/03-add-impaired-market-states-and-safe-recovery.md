# 03: Add Impaired Market states and safe recovery

**What to build:** Model oracle failures, stale pricing, and collateral-transfer restrictions as explicit market-scoped Impaired Market states. Restrict risk-increasing actions while keeping permitted repayment and recovery actions available and understandable to users.

**Blocked by:** 01: Establish one Isolated Market Borrower lifecycle.

**Status:** ready-for-agent

- [ ] A market can enter an explicit impaired state with a reason and observable transition.
- [ ] Invalid, stale, or unavailable oracle data cannot be used to increase risk or produce misleading safety decisions.
- [ ] Collateral-transfer restrictions affect only the affected Isolated Market and block the actions that require unsafe transfers.
- [ ] Repayment and other explicitly safe recovery actions remain available when the market state permits them.
- [ ] Market recovery requires a valid, observable transition and cannot silently restore unsafe operations.
- [ ] The frontend displays impairment reason, blocked actions, available recovery actions, and current market state.
- [ ] Foundry integration tests cover each impairment trigger, action gating, recovery, isolation, and safe repayment behavior.
