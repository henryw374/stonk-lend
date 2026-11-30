# 07: Separate Asset Discovery from Eligible Asset approval

**What to build:** Represent Asset Discovery as off-chain candidate metadata and keep it separate from governed on-chain eligibility. Only Risk Governance approval may create or activate an Isolated Market, and the frontend must communicate each lifecycle state clearly.

**Blocked by:** 01: Establish one Isolated Market Borrower lifecycle; 06: Add governed, timelocked risk controls.

**Status:** ready-for-agent

- [ ] Discovery records can be imported or represented without granting borrowing, liquidity, or collateral rights.
- [ ] Candidate assets expose the verification and approval information needed by Risk Governance.
- [ ] Only approved Eligible Assets can receive an Isolated Market and become usable collateral.
- [ ] Duplicate, invalid, unsupported, or revoked assets cannot create conflicting markets.
- [ ] Approval and revocation are governed, observable, and compatible with existing market positions.
- [ ] The frontend distinguishes discovered, pending review, approved, active, revoked, and impaired assets.
- [ ] Integration tests prove that discovery metadata alone never changes on-chain eligibility or market access.
