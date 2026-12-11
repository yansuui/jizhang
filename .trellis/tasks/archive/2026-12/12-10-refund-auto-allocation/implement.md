# Implementation

## Ordered work

1. Add focused failing regression tests for actual transaction creation/edit/replay, imports and upgrade.
2. Extend the existing income-allocation writer for system audit metadata and correct same-source no-op/status behavior; implement the common refund coordinator.
3. Wire all four ledger insert paths and refund updates atomically. Remove deleted/missing allocation sources from live summary issues.
4. Append upgrade migration 028, preserve all previous decisions and derive existing migration-test expectations for later versions.
5. Run the focused regressions, related financial/ledger/import suites, server lint/typecheck/build and shared build. Investigate all failures before reporting.
6. Review cross-layer bill marker, gross ledger semantics, funding/split exclusion, configuration freeze, removed-source behavior and private-ledger isolation; update affected inventories/contracts and record validation.

## Validation

- `pnpm --filter @jizhang/shared build`
- `pnpm --filter @jizhang/server exec vitest run test/refund-auto-allocation.test.ts`
- Targeted existing suites: fund-income-allocation, fund-budget-summary, transactions, transaction-fund-purpose, financial-planning-refunds, db, portability, platform-import, import-batch-confirm/regression as relevant.
- `pnpm --filter @jizhang/server lint`
- `pnpm --filter @jizhang/server typecheck`
- `pnpm --filter @jizhang/server build`
- `git diff --check` and scoped diff review.

## Boundaries

Use only synthetic `:memory:` databases or disposable test fixtures. No production/server/provider access, no remote builds, no native code edits. Implementation remains uncommitted and reviewable.

## Validation Record (2026-12-11, local and isolated)

- Focused refund and AI category apply/undo regressions: 3 suites, 37 tests passed (`refund-auto-allocation.test.ts`, `ai-spending-organization.test.ts`, `ai-organization.test.ts`).
- Related ledger/fund/import/migration regressions: 10 suites, 281 tests passed (`fund-income-allocation`, `fund-budget-summary`, `transactions`, `transaction-fund-purpose`, `financial-planning-refunds`, `db`, `portability`, `platform-import`, `import-batch-confirm`, `import-batch-regression`).
- Total targeted server validation: 13 suites, 318 tests passed; shared build, server build, server lint and typecheck passed.
- `git diff --check` passed after the final documentation edits and scoped diff review.
- No real ledger was opened or modified; no server was deployed and no iOS/Android build or device verification is claimed.
