# Financial Execution System (Phase 1)

## 1. Scope / Trigger

Implements Phase 1 of the four-purpose execution system (`/api/v1/financial-planning/*`). Upgrades the independent manual plan (`financial-plan.md`) into a salary-cycle, category-rule, and refund-net execution system without mutating real assets, bank accounts, or legacy ledger accounting rules.

## 2. Invariants & Domain Boundaries

1. **Pure logic lives in `@jizhang/shared/src/financial-execution.ts`**:
   - `allocateFinancialExecutionCents`: largest remainder method in BigInt with fixed tie order (growth, reserve, essentials, joy); exact income conservation down to 1 cent.
   - `resolveFinancialCycleWindow`: finite calendar-month windows in explicit IANA timezone; frozen existing windows never move; start-day grouping anchors to salary's same calendar month.
   - `resolveFinancialPurpose`: live expense explicit override > category rule > nearest frozen ancestor rule > unresolved.
   - `computeFinancialExecution`: gross expense minus attributed refunds; growth/reserve permanently `not-connected` in Phase 1 (no simulated savings).
2. **Immutable Revisions & Unmaterialized Balances**:
   - Only decision facts and source snapshots are persisted (`financial_config_revisions`, `financial_mapping_revisions`, `financial_period_revisions`, `financial_period_sources`, `financial_refund_splits`, `financial_refund_split_sets`).
   - Derived execution amounts, remaining, and coverage states are recomputed on read from live facts.
3. **Idempotency & Replay Protocol**:
   - Every mutation accepts a client-generated UUID `operationId`. Stored in `financial_operations` scoped by `actor_id`.
   - Replay lookup occurs before CAS or live validation: identical requests replay the original status and response; changed requests with the same key fail with 409 `FINANCIAL_OPERATION_MISMATCH`.
   - Failed validations roll back atomically and do not consume the operation key.
4. **Refund Lifecycle & Invalidation**:
   - New financial refund splits are stored independently of `refund_links`.
   - When an original expense or refund transaction changes amount, type, isRefund, or is soft-deleted, the entire split set is invalidated (`financial-source-lifecycle.ts`), requiring explicit user reconfirmation.
   - Converting a linked original expense to income remains a valid PATCH (200): `refund_links` stay attached so refund review can expose the original as `not-expense` and invalidate the affected split sets. Re-submitting those already-linked ids while editing the refund is allowed; adding a new link still requires a live, non-refund expense. Passing a new link set may remove or replace stale links.
   - Restoring a soft-deleted transaction never auto-reactivates split attribution.
   - Hard purging detaches split rows atomically, leaving a durable tombstone audit in `financial_refund_split_sets`.

## 3. Endpoints

- `GET /api/v1/financial-planning/capabilities`: feature support flags, limits, and server timezone.
- `GET/PUT /api/v1/financial-planning/config`: prospective configuration (ratios sum to 10000 bps, essential baseline, target months, cycle, timezone) with revision CAS.
- `GET/PUT /api/v1/financial-planning/category-rules`: full replacement category mapping with `expectedTopologyToken` CAS.
- `GET /api/v1/financial-planning/sources/salaries`: paginated salary facts for grouping and confirmation.
- `POST /api/v1/financial-planning/periods/preview`: read-only period preview and deterministic `previewToken`.
- `POST /api/v1/financial-planning/periods/confirm`: atomic period creation or revision confirmation.
- `POST /api/v1/financial-planning/periods/:periodId/reconcile`: period reconciliation after source facts or mapping changes.
- `GET /api/v1/financial-planning/periods`: paged confirmed periods.
- `GET /api/v1/financial-planning/periods/:periodId?revision=N`: a selected frozen decision revision.
- `GET /api/v1/financial-planning/periods/:periodId/revisions?limit=10&offset=0`: paged confirmed revisions, newest revision first. Each item is a `FinancialPeriod`: `decision`, `confirmedIncomeCents`, and source snapshots are historical; `verifiedIncomeCents`, source statuses and warnings are current consistency checks, not historical actual balances. Android history is read-only and formats `decision.ratiosBps` and `window.timeZone`; `window.end` is exclusive. Empty confirmed-period history does not imply that legacy `financial.plan.v1` (single latest manual scenario) was not saved; never fabricate execution history from that input.
- `GET /api/v1/financial-planning/periods/:periodId/execution`: period execution metrics, envelope reference, and provisional coverage flags.
- `GET /api/v1/financial-planning/execution`: current latest period execution (home card endpoint).
- `GET/PUT /api/v1/financial-planning/bill-purposes/:transactionId`: bill-level purpose override with CAS.
- `GET/PUT /api/v1/financial-planning/refunds/:refundId/splits`: refund review queue and multi-original split confirmation.
- `GET /api/v1/financial-planning/operations/:operationId`: operation replay recovery.

## 4. Automatic Refund-Income Allocation

### 1. Scope / Trigger

Apply this contract when a refund income is newly saved/imported, edited, reclassified by either AI organization service, or when migration 028 upgrades a ledger. The allocation is a four-purpose fund decision attached to the existing transaction; it never creates a salary or changes ordinary income/expense totals.

### 2. Signatures

- Ledger writers call `allocateRefundIncome(db, { transactionId, actorId, operationId, now, sourceCreated? })` inside their existing SQLite transaction.
- AI category rewrite/undo calls `refreshRefundIncomeAllocation(db, { transactionId, operationId?, now })`; this refreshes only an already active ratio allocation and does not create one for an undecided bill.
- Migration 028 calls `backfillRefundAllocations(db)` once through the existing versioned migration runner.
- No new HTTP route or request field is added. The bill response's existing additive `fundIncomeAllocated` marker is true only when an active allocation still matches the current transaction source facts (token, amount and frozen targets); an expired allocation is hidden from list/detail DTOs and the summary reports it as unassigned, while its revision history remains for explicit reconfirmation.

### 3. Contracts

- A newly created refund, including native CSV/platform CSV/confirmed merged import, is allocated using the current valid fund ratios in the same transaction as the bill. Preview/review remains read-only. A failed allocation rolls back the whole bill/import write.
- Editing a refund with an active allocation updates its source token and cents using its frozen ratios; ratio-config changes do not rebalance it. Note/tag-only edits are token no-ops.
- Editing any allocation-source fact of a non-refund income (amount, type, category, account, date or isRefund) invalidates its active allocation; note/tag edits preserve it. The DTO and summary share the same source validation, so a stale active row can never display as confirmed, and the existing explicit reallocation path re-confirms against the new source with the next revision.
- AI category apply/undo refreshes the active allocation token after updating `category_id`, before the encompassing SQLite transaction commits. No active allocation means no refresh and no automatic creation.
- Migration 028 allocates only live refund-income rows lacking both any income-allocation history and any refund split set/split row. Existing confirmed, cleared, invalidated or purged decisions remain on their pre-existing review path. Invalid fund configuration is not guessed: migration skips the backfill; a regular new refund write fails atomically.
- `sourceCreated: true` is reserved for genuinely inserted receipts, including a new/imported refund reusing a purged ID. An edit must not use it: historical split audits (including purged tombstones) block automatic creation. Deleted/purged transactions fund nothing; restoring an old refund does not revive its prior split attribution.
- An allocated refund is counted once by continuous four-purpose funds and no longer credits original-purpose refund splits. The ledger still reports the gross income and account arithmetic remains unchanged.

### 4. Validation & Error Matrix

| Condition | Required outcome |
|---|---|
| New live income refund and valid current config | Store one frozen allocation revision in the bill writer's transaction; report `fundIncomeAllocated: true` |
| Ordinary income or expense | Do not auto-allocate |
| Active allocation with identical source token | No-op; preserve revision and ratios |
| Existing allocation with changed refund source facts | Append a revision under the frozen ratios |
| Historical split decision exists, no active ratio allocation, ordinary edit | Keep the decision unresolved for its original review path; do not create allocation |
| New source reuses an ID with old purged split audit | Allocate the new source; old audit remains immutable |
| Invalid configuration during ordinary new refund write | Fail and roll back ledger plus allocation |
| Invalid configuration during upgrade backfill | Leave refund unresolved; do not guess ratios or block ordinary ledger startup |

### 5. Good / Base / Bad Cases

- **Good:** Insert 3000 cents under 25/15/50/10 and atomically persist 750/450/1500/300 cents. AI recategorization updates the token while preserving those ratios.
- **Base:** Replaying an import or editing only note/tags leaves the active allocation revision unchanged.
- **Bad:** Automatically allocate a historical refund that has an invalidated/purged split-set audit during an ordinary edit, or refresh only the transaction but not its active allocation token during AI reclassification; either loses the user's review decision or makes the fund summary report a stale source.

### 6. Tests Required

- `refund-auto-allocation.test.ts`: assert direct and import writes, rollback, integer-cent conservation, one-time/idempotent migration, ratio freezing, purged-ID reuse, and that a historical split decision survives ordinary edits.
- `ai-spending-organization.test.ts` and `ai-organization.test.ts`: assert allocation token/revision changes on category apply and undo in the same transaction; the token must equal the current transaction facts after each operation.
- Related ledger/fund/financial-refund tests must continue to assert gross account/income semantics and no double credit from legacy refund splits.

### 7. Wrong vs Correct

#### Wrong

```ts
allocateRefundIncome(db, { transactionId, actorId, operationId, now, sourceCreated: true });
// Called from PATCH/AI edit: bypasses a prior split-review audit.
```

#### Correct

```ts
// New row/import only: may reuse an old purged ID's audit identity.
allocateRefundIncome(db, { transactionId, actorId, operationId, now, sourceCreated: true });

// Existing AI category rewrite: refresh only an existing allocation, preserving frozen ratios.
refreshRefundIncomeAllocation(db, { transactionId, operationId, now });
```
