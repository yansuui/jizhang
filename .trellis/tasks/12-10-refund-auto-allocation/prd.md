# 退款收入自动分配到四用途

## Goal

Refund income should enter the continuous four-purpose funds automatically so recording or importing a refund does not leave received money outside the plan.

## Background

- `financial-fund-income-allocation.ts` already persists frozen ratio allocations without creating salary records, and the fund summary excludes allocated refunds from original-purpose refund credits.
- `TransactionService.createInternal` / `writeUpdate`, CSV/platform import and merged import currently never invoke that allocation.
- Migration 026 intentionally left existing income unresolved. This change adds a separate migration for previously undecided refund income only.
- The user requested the repair and explicitly disabled approval questions; implementation proceeds within that instruction.

## Requirements

1. Newly saved refund income, including imports and a transaction changed into a refund, receives an atomic ratio allocation using the current valid fund configuration.
2. Existing live refunds with no prior income allocation or financial refund-split decision receive a one-time allocation during upgrade. Previously confirmed or invalidated decisions are preserved for their existing review path.
3. Editing an allocated refund refreshes its source facts and amount using its frozen ratios; changing default ratios must not rebalance history. Note/tag-only changes must not create another allocation revision.
4. A refund contributes only once to funds, never creates salary records, and ordinary ledger income/expense and account arithmetic retain their current semantics.
5. Failed writes roll back both the ledger and allocation. Replays and repeated imports never create a second allocation. Deleted/purged receipts contribute no funding or active allocation issue.

## Acceptance Criteria

- [x] A 3000-cent refund is automatically split into 750/450/1500/300 cents under default ratios; the bill reports `fundIncomeAllocated: true` immediately.
- [x] Custom ratios and 1-cent rounding conserve the exact receipt amount.
- [x] Guarded replay returns the original bill and keeps one allocation revision; manual confirmation after auto-allocation is a no-op for the same source.
- [x] Refund edits preserve frozen ratios; unrelated edits do not add revisions; delete/restore has no duplicate fund credit.
- [x] Native CSV, platform CSV and merged confirmed imports allocate refunds only at commit, preserve preview read-only behavior, and retain deduplication/atomic rollback.
- [x] Upgrade allocates only undecided live refunds once, preserves bill facts and previous decisions, and is idempotent.
- [x] Focused regressions, affected-package lint/typecheck/build and diff checks pass; implementation and device/deployment evidence remain distinct.

## Out of Scope

No UI redesign, ordinary-income auto-allocation, salary behavior changes, legacy period refund arithmetic changes, production access/deployment, remote CI/IPA packaging, unrelated refactoring or real-ledger repair execution.
