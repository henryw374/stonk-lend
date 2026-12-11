# Wagmi UI and wallet-driven user flows

The frontend is a React and wagmi application for the isolated tokenized-equity lending protocol. It must present the complete discovered market catalog, support distinct borrower and lender workflows, and make wallet, market, capacity, validation, and transaction state visible without requiring page refreshes. The UI is intentionally tested through real wallet-shaped flows rather than only isolated component tests.

## Wallet and connector behavior

- Production exposes one working MetaMask connector and must not show a separate injected or test connector.
- Test-drive mode exposes deterministic mock connectors named Wallet B and Wallet C; test-only connector details must not appear in normal UI copy.
- The UI must support connecting, disconnecting, switching between wallets, reconnecting a prior wallet, and showing the connected address/status.
- The primary multi-wallet scenario is:
  1. Connect Wallet B, select AAPL, deposit collateral, and verify that borrowing is unavailable without lender liquidity.
  2. Disconnect Wallet B, connect Wallet C, and supply USDC liquidity.
  3. Reconnect Wallet B and borrow against its deposited collateral.
- Local Anvil restarts can leave MetaMask with stale activity or nonce state.
  The frontend delegates nonce management to wagmi and the connected wallet;
  recovery is handled by clearing the local network's activity data in
  MetaMask and comparing the node's `latest` and `pending` nonces when needed.
  Production transaction behavior must not depend on local-chain recovery steps.

## Market discovery and selection

- The selector must display the full onchain catalog, not only active markets. Eligible, active, revoked, and impaired statuses must remain distinguishable.
- At least ten cataloged markets should be visible when the catalog contains them; inactive markets are still selectable.
- The market selector is a persistent menu, not a native control that closes on mouseup. It closes only after selecting an option, clicking outside, or pressing Escape.
- Selecting or activating a market must update dependent UI state automatically. Activation must refetch or otherwise react to the registry event/receipt and must not require a browser refresh.
- Eligible markets do not expose activation controls or active/inactive status.
  The first lending action activates an eligible market atomically with the
  requested action, as specified by ADR 0003.
- Registry/token metadata probing errors from a wallet must not be treated as activation failure when the activation transaction itself succeeds.

## Borrower experience

- The page defaults to Borrower view.
- Borrower view contains only borrower-relevant controls: collateral deposit, USDC borrow, repayment, collateral withdrawal, and the current position.
- The market menu shows wallet-held collateral, deposited collateral value, and available initial borrowing capacity for each market.
- Borrow capacity is constrained by both collateral-derived capacity and available market liquidity.
- The borrower position panel shows current LTV and the borrower's effective borrowing LTV (liquidation threshold less safety margin) as a muted reference, with a warning when current LTV exceeds it.
- Deposit, borrow, and repayment inputs validate allowable amounts while the user types.
- Each input shows a live amount-remaining hint:
  - collateral remaining in the wallet;
  - USDC initial borrowing capacity remaining;
  - repayable debt remaining, limited by outstanding debt and wallet USDC.
- Amount inputs expose a compact Max control that fills the current valid
  maximum without submitting a transaction.
- A valid repayment amount previews the proportional collateral refund expected
  from the repayment transaction.
- Inputs should default to a valid amount where that is useful, or remain empty where an empty input is the safer default.
- Position status must be context-sensitive: it should distinguish wallet/market selection guidance, loading, a loaded position, activation requirements, confirmations, and failures. It must not say “Select a wallet and market” when both are already selected.

## Lender experience

- A Borrower/Lender toggle appears before market selection. Switching to Lender view changes the page to lender-relevant controls only.
- Lender view contains USDC supply, market claim, and liquidity withdrawal controls.
- The market menu shows the dollar amount of market assets available to lend against.
- Supply and liquidity-withdrawal inputs validate allowable amounts while typing.
- Each lender input shows a live amount-remaining hint:
  - USDC remaining in the wallet for supply;
  - provider withdrawal claim remaining for liquidity withdrawal.
- Invalid supply or withdrawal actions must be visibly marked and disabled.

## Transaction and error UX

- Every onchain action has its own pending/disabled state and reports confirmation or failure in the visible status area.
- Transaction validation must prevent obviously invalid submissions before wallet signing.
- Approval and execution flows must remain explicit and observable.
- After a transaction confirms successfully, all lending amount inputs reset to
  `0`; failed, rejected, or unconfirmed transactions preserve the entered
  values so the user can retry or adjust them.
- Anvil output is persisted to `.logs/anvil.log`, with configurable log directory/file overrides, so slow or pending local transactions can be diagnosed.
- Wallet metadata calls such as `symbol()` against non-token contracts may appear in Anvil logs; these probes are not protocol failures unless the associated transaction fails or remains unconfirmed.

## UI test requirements

Playwright tests run in test-drive mode with deterministic mock wallets and use plain-English test and step descriptions. The suite must cover:

- complete catalog discovery, including inactive assets;
- activation and automatic post-activation UI updates;
- persistent market selection behavior;
- borrower collateral deposit and liquidity-gated borrowing;
- borrow-limit validation and market isolation;
- repayment and collateral withdrawal;
- proportional collateral refunds on partial and full repayment;
- lender USDC supply, claims, and liquidity withdrawal;
- wallet switching between Wallet B and Wallet C;
- borrower and lender market summaries;
- validation and remaining-amount hints for every supported amount input;
- position loading, confirmation, and failure messaging.

The UI remains intentionally narrower than the full Foundry protocol suite:
impairment, bad-debt, governance, and other operations without user-facing
controls remain contract-test concerns until corresponding UI actions are
added. Direct liquidation is exposed in the lender view as specified by ADR
0004.
