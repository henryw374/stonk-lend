# Production-Oriented Isolated Tokenized-Equity Markets

The application will be rebuilt as a production-oriented Base prototype for self-custody retail borrowers who borrow native USDC against governance-approved Coinbase-issued tokenized equities. Each equity gets an isolated market funded by liquidity providers, with utilization-based rate snapshots, bounded Dutch-auction liquidation, explicit impaired-market and bad-debt states, and governed/timelocked risk controls. The Base tokenized-stocks API is discovery-only; on-chain governance remains authoritative for eligibility and parameters.

This replaces the current single-pool mock-basket model because owner-funded liquidity, shared collateral debt, direct collateral seizure, fixed interest, and mock-only assets do not represent the agreed product boundary or isolate asset-specific failures.
