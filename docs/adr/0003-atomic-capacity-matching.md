# Atomic capacity matching with pooled lender claims

We combine market activation with the initiating borrower or Lender action, and match pending borrow requests FIFO when liquidity is supplied or repaid. Pending requests create no debt or interest until funded; lender claims remain pooled and pro-rata rather than becoming lender-specific loan ownership, preserving the existing market accounting model while making the user experience atomic and predictable.

The registry performs activation and token movement in the same transaction as the first action, so a failed action rolls back activation. Later matching is triggered by explicit liquidity events—Lender deposits and repayments—because contracts do not execute themselves when capacity changes.
