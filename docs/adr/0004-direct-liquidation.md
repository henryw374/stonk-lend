# ADR 0004: Direct full-repayment liquidation

## Status

Accepted

## Context

The prior sale-based liquidation design added substantial state and settlement
complexity, but the frontend had no liquidator workflow. Lenders need a
simple, explicit recovery path when a borrower position becomes unsafe.

## Decision

An eligible liquidator may call `liquidate(borrower)` for an unsafe position.
The liquidator must transfer the borrower's full accrued debt in canonical
USDC. The market then clears the borrower's debt, transfers all collateral to
the liquidator, and emits `Liquidated` in the same transaction.

Healthy positions, empty positions, and markets whose collateral transfers are
paused are rejected. A failed full repayment leaves the position unchanged.
The direct path is the only liquidation integration path. Reserved storage
slots retain the existing UUPS layout, but no sale-based entry points remain.

## Consequences

- Lenders receive repayment through the market's existing cash and debt
  accounting without sale pricing or expiry state.
- Liquidators receive a predictable, full-position collateral transfer.
- Partial liquidation and sale price discovery are not supported.
- The lender view exposes a borrower-address input and direct liquidation action.
- Reserved legacy storage remains only to preserve upgradeable proxy layout.
