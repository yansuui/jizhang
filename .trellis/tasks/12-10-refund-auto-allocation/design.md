# Design

## Boundary and data flow

Ledger writes own receipt creation. They call a small refund-allocation coordinator after inserting/updating the transaction, inside their existing SQLite transaction. The coordinator reuses the current configuration reader and existing income-allocation writer; it never creates another operation or salary record. The shared integer-cent allocator remains the only allocation arithmetic.

`ledger save / confirmed import -> receipt -> frozen income allocation -> existing fund summary -> native plan/widget`

For refunds with an existing ratio allocation, the coordinator reuses its frozen ratios. For refunds with an existing legacy split-set decision but no ratio allocation, it leaves the decision untouched. Automatic audit records have a dedicated reason and may carry null actor/operation for system migration/import paths; HTTP manual allocation still requires its existing authenticated actor and UUID.

## Expected changes

- Add `financial-fund-refund-allocation.ts` for the common coordinator; minimally extend `financial-fund-income-allocation.ts` for automatic audit metadata.
- Wire the coordinator into `transaction-service.ts`, `portability-service.ts` (native CSV and legacy platform CSV) and `import-batch-service.ts` (confirmed merged import only).
- Ignore absent/deleted allocated receipts in `financial-fund-summary.ts`; do not fabricate a live review issue for removed money.
- Append migration 028 in `db/migrate.ts`, with a new module that allocates only live refund income lacking any prior allocation/split-set decision. Existing migrations remain unchanged.
- Add focused refund regression tests; update migration expectation assertions to derive later versions from `MIGRATIONS`.
- Update affected Android inventory entries/API/gaps/change log, iOS inventory and financial contracts. No native source or UI layout changes.

## Compatibility

No route or request field changes. The existing additive `fundIncomeAllocated` bill field becomes true on a successful refund commit. Old clients continue to record refunds with the same payload. Ordinary income still follows its existing explicit allocation/classification path. Existing legacy financial period splits are preserved; the continuous fund summary's ratio allocation excludes refund split credit to avoid double counting.

## Failure and rollout

The caller's transaction rolls back ledger, links, allocation, audits and operation response together. Invalid configuration must not silently use a new default. Upgrade runs under the existing migration backup/transaction mechanism. No real databases are opened by development verification. Code rollback can read the additive allocation rows and migration record.
