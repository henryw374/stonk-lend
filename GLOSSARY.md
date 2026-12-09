# Stock-Backed Lending

This context defines the retail lending product for Base tokenized equities. It distinguishes asset eligibility, lending markets, liquidity claims, and risk states so the product's purpose remains clear as the prototype is rebuilt.

## Participants and assets

**Borrower**:
A self-custody user who pledges an eligible tokenized equity to receive a canonical stablecoin loan.
_Avoid_: Trader, investor

**Lender**:
A participant who supplies the canonical stablecoin to an isolated lending market in exchange for a pro-rata claim on that market's assets and earnings. The protocol's formal accounting term remains **Liquidity Provider**.
_Avoid_: Depositor

**Liquidity Provider**:
The protocol accounting term for a Lender whose pooled claim is represented by market shares.
_Avoid_: Lender when describing accounting state

**Liquidator**:
A participant who repays an unsafe borrower position through the market's liquidation process and acquires eligible collateral through the bounded sale.
_Avoid_: Seizer

**Tokenized Equity**:
An issuer-backed token on Base representing a defined equity exposure and subject to that issuer's transfer and holder restrictions.
_Avoid_: Stock token, synthetic stock

**Eligible Asset**:
A Base B20 tokenized equity recorded from the Coinbase catalog with a validated Chainlink NAV feed. Cataloged assets are automatically eligible; governance does not approve each asset before activation.
_Avoid_: Listed asset, supported token

**Canonical Stablecoin**:
The single stablecoin borrowed and supplied across the protocol's markets: native USDC on Base.
_Avoid_: Mock USDC, borrow currency

**Pending Borrow Request**:
The portion of a borrower's collateral-supported borrowing capacity that has not yet been funded by market liquidity.
_Avoid_: Unfunded debt, reserved loan

**Funded Debt**:
The portion of a borrow request that has been matched with market liquidity and is accruing interest.
_Avoid_: Pending debt

**Proportional Collateral Refund**:
The eligible collateral returned in the same transaction as a repayment, calculated as the repaid debt fraction of the borrower's remaining collateral; full repayment returns all remaining collateral.
_Avoid_: Collateral bonus, lender-specific collateral

**Available Cash**:
Stablecoin held by an isolated market that is not currently represented by funded borrower debt and remains available under the market's withdrawal rules.
_Avoid_: Idle funds

**Market Capacity Estimate**:
A live estimate of how much of a Lender's proposed deposit can be matched immediately against pending borrower demand; it is not lender-specific loan ownership.
_Avoid_: Guaranteed allocation

**Safety Margin**:
A Borrower's per-market buffer, expressed in basis points, between the market Liquidation Threshold LTV and the Borrower's effective initial borrowing LTV. It defaults to 15% (1,500 bps), can be updated at any time, and must leave an effective LTV strictly above 10%.
_Avoid_: Maximum initial
, max LTV

**Liquidation Threshold LTV**:
The loan-to-value ratio at which a Borrower position becomes unsafe and eligible for liquidation. It defines the boundary for maximum safe collateral withdrawal and remains independent of the Borrower's Safety Margin.
_Avoid_: Maximum LTV, max LTV

## Markets and risk

**Isolated Market**:
A lending market for one eligible tokenized equity and the canonical stablecoin whose collateral, liquidity, debt, and losses are not shared with other markets.
_Avoid_: Shared pool, basket

**Dutch Auction**:
A bounded liquidation sale whose offered price changes over a defined interval until eligible buyers acquire the collateral or the sale expires.
_Avoid_: Direct seizure, instant liquidation

**Impaired Market**:
An isolated market whose oracle, collateral transferability, or other required safety condition is unavailable or unreliable, causing risk-increasing actions to be restricted.
_Avoid_: Paused market, frozen pool

**Bad Debt**:
Debt remaining after an impaired or failed liquidation cannot recover enough value from the borrower's collateral.
_Avoid_: Liquidation loss, unpaid loan

**Risk Governance**:
The governed, timelocked authority that configures bounded market parameters, coordinates impairment and recovery, upgrades market proxies, and can emergency-revoke an asset.
_Avoid_: Owner, administrator

**Asset Discovery**:
The catalog-backed process of recording Coinbase Base B20 tokenized-equity records and their Chainlink NAV feeds onchain. A recorded catalog entry is automatically eligible for permissionless one-transaction market activation; governance can add newly listed assets and revoke unsafe assets.
_Avoid_: Asset registration, allowlisting
