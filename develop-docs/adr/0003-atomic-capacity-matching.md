# Atomic capacity matching with pooled lender claims

## Context

The lending experience should make isolated markets feel immediately usable without
exposing market lifecycle mechanics. A borrower or Lender should not need to
understand whether a cataloged market has already been activated, and lending
actions should preserve the existing isolated-market accounting model rather than
introducing lender-specific loan ownership.

Liquidity and collateral can arrive in either order. A borrower may deposit
collateral before liquidity exists, and a Lender may supply USDC before any
borrower has deposited collateral. The protocol therefore needs an explicit
pending state while preserving the distinction between collateral, funded debt,
available cash, and a Lender's pooled claim.

## Decision

### Hide lifecycle mechanics and make first actions atomic

- The user-facing catalog includes all eligible cataloged markets and does not
  expose active/inactive status or a separate activation control.
- The first borrower or Lender action for an eligible market activates that
  market and performs the requested action atomically.
- If activation, token movement, or the requested action fails, the whole
  transaction reverts, including the activation.
- Risk impairment, revocation, and other safety restrictions remain protocol
  behavior; hiding ordinary activation does not bypass those controls.

### Borrower capacity is automatic and may be pending

- Depositing collateral requests the effective initial borrowing capacity derived from the borrower's safety margin
  supported by the deposited collateral and the market's available liquidity.
  This capacity is below the liquidation threshold LTV so the position retains
  the borrower's safety margin. There is no lower borrow-target input; a borrower borrows
  less by depositing less collateral.
- If sufficient USDC is available, the supported amount becomes funded debt
  immediately and follows the existing interest and risk rules.
- If liquidity is insufficient, the collateral deposit still succeeds and the
  unfunded portion becomes a Pending Borrow Request.
- A Pending Borrow Request is not debt, does not accrue interest, and is not
  treated as a lender-specific reservation.
- A borrower may withdraw collateral that has no funded-debt claim against it.
  Withdrawing unclaimed collateral reduces the corresponding pending request.
- The UI previews, while collateral is being entered, the expected total
  capacity, the amount funded immediately, and the amount that will be funded
  when later liquidity arrives. The submitted action uses the same maximum
  request model as the preview. When no liquidity is available yet, the UI
  explains that deposited collateral will be funded when a Lender supplies USDC
  without exposing market activation mechanics.

### Repayment can release collateral proportionally

- Repaying funded debt may either return collateral in the same transaction or
  retain the collateral for a separate withdrawal.
- The collateral-returning action returns the same fraction of the borrower's
  remaining collateral as the amount repaid represents of total debt, including
  accrued interest.
- Full repayment with collateral withdrawal returns all remaining collateral.
  Repayment-only leaves collateral deposited while still returning liquidity to
  the market and triggering pending-borrow matching.
- The UI previews the expected collateral refund for a valid repayment amount;
  the onchain calculation is authoritative if interest accrues between preview
  and execution.

### Lender supply is automatically matched

- Supplying USDC automatically matches as much pending borrower capacity as the
  market can fund.
- Matching is FIFO across pending borrower requests.
- Any supplied USDC that cannot currently fund collateral remains unlent
  liquidity in the market and can fund later borrower requests.
- The UI shows the expected amount matched immediately and the amount that will
  remain awaiting collateral.
- A Lender may supply liquidity before any collateral exists; this is valid and
  leaves the unmatched amount available in the market.

### Explicit events trigger pending matching

Smart contracts do not execute themselves when state becomes matchable. Pending
requests are therefore matched by explicit state-changing liquidity events:

- Lender supply triggers matching.
- Borrower repayment returns liquidity and also triggers matching.
- Later matching creates funded debt only for the amount actually matched.

### Pooled lender accounting remains unchanged

- Lender claims remain pooled and pro-rata through market shares.
- The protocol does not assign individual borrower loans to individual Lenders.
- A Lender's position is described by total deposited claim, the portion
  currently loaned out, and the amount currently available to withdraw.
- Available withdrawal is constrained by both the Lender's claim and market cash.
- Unlent liquidity is market cash that is not currently represented by funded
  borrower debt and remains subject to the existing withdrawal rules.

## User-visible consequences

- Borrower and Lender market lists show the cataloged markets without lifecycle
  status controls.
- In Borrower view, each market summary shows:
  - token amount held in the wallet;
  - deposited collateral, funded debt, and pending borrow position;
  - unlent market liquidity.
- In Lender view, each market summary shows:
  - unlent market liquidity;
  - deposited claim, loaned-out amount, and available withdrawal.
- The selected-market views provide the same position figures in dedicated
  borrower and Lender position panels.
- Display-only token amounts use thousands separators and two decimal places.
  The complete token-precision value remains available through a tooltip.
  Transaction inputs are not rounded or reformatted.
- After a transaction confirms successfully, every amount input involved in the
  lending UI resets to `0`. Failed, rejected, or unconfirmed transactions leave
  the user's entered amount unchanged.
- Repayment controls show the expected collateral refund, and collateral that
  remains after a partial repayment stays available through the existing
  withdrawal rules.

## Consequences

This preserves isolated collateral, debt, liquidity, risk, and loss accounting
while allowing either side of the market to arrive first. Users receive one
predictable action instead of an activation step, and pending demand is explicit
without being misrepresented as debt or guaranteed lender allocation.

The trade-off is that matching remains dependent on a later explicit transaction:
the protocol cannot promise that pending capacity will be funded without a
Lender supply or repayment event. The UI must therefore distinguish funded debt,
pending demand, unlent liquidity, and withdrawable pooled claims at all times.
