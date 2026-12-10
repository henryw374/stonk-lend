# Contributing

do not be concerned with preserving proxy storage compatibility - for now

## Change and validation workflow

Business requirements that change protocol behavior or user experience must be
recorded in the relevant ADR under `docs/adr/` and reflected in the glossary
when they introduce or redefine domain terminology. The implementation and
tests should be updated alongside the ADR so the decision, behavior, and
validation remain consistent.

For each code change, run the smallest checks that cover the affected layer:

- Solidity: `forge build --skip script` and the relevant `forge test` selector;
  run the full `forge test` suite when contract behavior or shared accounting
  changes.
- Frontend: `cd frontend && npm run build` and the relevant Playwright test;
  run `cd frontend && npm run test:e2e` for user-flow or cross-wallet changes.
- ABI changes: after the Solidity build, run `python3 /tmp/gen_abi.py`, then
  repeat the frontend build.
- Always run `git diff --check`. Remove `frontend/test-results` after
  Playwright runs.

Solidity commands run from the repository root. Frontend commands run from
`frontend/`.
