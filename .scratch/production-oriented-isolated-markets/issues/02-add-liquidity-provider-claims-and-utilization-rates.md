# 02: Add Liquidity Provider claims and utilization-based rates

**What to build:** Give Liquidity Providers a market-specific claim on supplied native USDC and market earnings. Borrower interest must respond to market utilization through explicit rate snapshots, and the frontend must show the inputs and resulting balances.

**Blocked by:** 01: Establish one Isolated Market Borrower lifecycle.

**Status:** ready-for-agent

- [ ] A Liquidity Provider can supply native USDC to one Isolated Market and receive an account-based pro-rata claim.
- [ ] Liquidity Provider withdrawals respect available market liquidity and preserve the market's accounting invariants.
- [ ] Utilization is calculated per market and drives a bounded interest-rate model.
- [ ] Rate changes are checkpointed in explicit snapshots and accrue deterministically over time.
- [ ] Borrower debt, Liquidity Provider claims, supplied liquidity, earnings, and withdrawals reconcile within the market.
- [ ] The frontend displays market liquidity, utilization, current rate, claim balance, and available withdrawal amount.
- [ ] Foundry integration tests cover supply, withdrawal, utilization transitions, rate snapshots, rounding, and concurrent Borrower/Liquidity Provider activity.
