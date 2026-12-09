# Domain docs

This repository uses a single-context domain layout:

- `GLOSSARY.md` defines the vocabulary for Stock-Backed Lending.
- `docs/adr/` contains system-wide architectural decisions.

## Before exploring

Read `GLOSSARY.md` and any ADRs relevant to the area being changed. Use glossary terms in issue titles, specifications, refactor proposals, hypotheses, and tests. Do not silently override an ADR; surface any conflict explicitly.

## Domain vocabulary

Prefer the glossary terms `Borrower`, `Liquidity Provider`, `Liquidator`, `Tokenized Equity`, `Eligible Asset`, `Canonical Stablecoin`, `Isolated Market`, `Direct Liquidation`, `Impaired Market`, `Bad Debt`, `Risk Governance`, and `Asset Discovery`. Avoid glossary-listed alternatives such as “trader”, “investor”, “stock token”, “shared pool”, “direct seizure”, and “owner”.
