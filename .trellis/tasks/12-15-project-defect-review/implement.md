# Review and verification plan

1. Record the Git baseline and existing changes. Read current accounting and native-client contracts before evaluating a finding.
2. Check the existing local baseline from the workspace root with `pnpm --filter @jizhang/shared build`, `pnpm -r run typecheck`, `pnpm -r run lint` and `pnpm -r run test`. Record each result separately.
3. Verify service behavior in fresh SQLite memory databases using the server package's `node --import tsx --input-type=module`. Use test transactions and a fixed clock. Compare the individual source rows, returned DTOs, summaries and client-side actions. Stop any experiment requiring a live ledger or real provider.
4. Review native source paths and assistant streaming independently. Cross-check each finding against the call sites, UI restrictions and existing tests. Merge duplicate symptoms with a shared cause.
5. Publish the priority list with reproduction notes, evidence levels, source anchors and gaps. Re-read planning artifacts, check context files, and compare the final worktree with the baseline.

## Selected implementation after review

6. Preserve the existing local work and use the two reproductions in research/stream.md. Limit implementation to findings 15 and 16. Run steps 7 and 8 in parallel.
7. R4. Add native bracket-led prose and rejection tests in ai-responses-stream.test.ts, reproduce the failure and narrow the recovery guard in ai-responses-stream.ts.
8. R5. Add framing tests in ai-provider-sse.test.ts, including split CRLF, an open CR stream and Chat validation. Fix ai-provider-service.ts without decoding a post-completion tail.
9. Review both changes together against backend specs. Run focused provider tests, shared build and workspace lint, typecheck and tests from step 2. Record results and limits. Compare against the original local files before any staging.

## Completed results

- R4 and R5 are implemented in the adapter, shared envelope recovery and transport layers with targeted unit and route regressions. The shared recovery check ensures final-turn persistence agrees with provisional stream validation. The separate finding 13 remains unchanged.
- Focused coverage passed 5 files and 201 tests. Full workspace lint and typecheck passed. Full workspace tests passed with shared 405/405 and server 1,620/1,620.
- A supplementary synthetic matrix passed 1,964 CR/LF/CRLF Chat and Responses streams, mixed delimiters and byte-wise splits. No live provider, database or device was used.
- Source and test files were compared with their pre-existing workspace contents. Preserve earlier user changes, including the other active Trellis task and existing client inventories.

## Follow-up 2026-12-16 (user asked to complete finding 13)

- R6. Explicit final-answer streams now keep a single JSON object followed by explanatory prose: the adapter feeds the strict tokenizer only the first balanced object (plus trailing JSON whilespace) and holds the prose tail back, never emitting it. At completion the whole text is judged by the same single-envelope recovery rules as the buffered path and the recovered object must equal the streamed object, so no repair can rewrite public text. Second objects, fence tails, brace-bearing tails and malformed objects still fail with only the already-emitted object text retained.
- Added 13 unit regressions in `ai-responses-stream.test.ts` and 3 composed route regressions in `assistant-stream-routes.test.ts`; the new unit regressions failed 13 times against the restored pre-fix adapter, then 88 unit + 71 route tests passed with the fix.
- Specs (`assistant-streaming.md`, `ai-provider.md`), the Android A100 note plus a change-log row, the iOS AI configuration note and the review/stream records were updated. Client source was not changed; no real provider, device or ledger was used.
- Follow-up verification: 8 test files / 307 tests passed (`ai-responses-stream` 88, `assistant-stream-routes` 71, `assistant-stream` 32, `ai-provider-sse` 11, `ai-provider-headers` 35, `assistant-envelope-recovery` 15, `assistant-image` 26, `ai-provider-protocols` 29); shared build, server typecheck, lint and build all passed. The 13 new unit regressions failed against the pre-fix adapter (75 old tests passed there).

## Remaining non-Android findings (2026-12-16 follow-up)

- R7. Reproduce and fix the remaining findings that do not require Android changes: CSV 01/02/05/14, server-side 06 plus 11, transaction/funds 07/08/12, and iOS 09/10. Parallel subagents owned disjoint files; Android files were not touched.
- R7.1 CSV: type-aware category resolution, ambiguity rejection for duplicate live account/category names, explicit stale-purpose clearing for reused ids with fresh blank imports staying revision 0/unresolved, historical revision high-water mark for reused bill-purpose events, and backslash/pipe tag escaping with legacy import compatibility. After independent review: reimports now reset the previous explicit fund-purpose latch at the history revision floor (non-empty imports write an event at floor+1), any reused id with bill-purpose history lifts the transaction revision, and `writeBillPurposeOverride` floors `nextRevision` above the highest historical event. `review-csv-regressions.test.ts` now has 17 tests (failed 11/14 initially, then 4/17 against the pre-follow-up sources); all pass with existing portability tests.
- R7.2 Tags/routes: hierarchy rename atomically rewrites live bills' tag spilling while preserving ids, `ensureTag` allocates a fresh id when a renamed/soft-deleted row owns the derived id, flat rename/delete normalise consistently, and the delete-tag route uses Fastify's single decode so literal `%` works. New `review-tag-regressions.test.ts` (10 tests) failed 3 before; Android `+` for spaces remains an Android-side gap.
- R7.3 Transaction/funds: active income allocations expire on source-fact edits and DTOs share summary source/target validation; original→income conversion remains allowed and keeps existing refund links for review, existing links can be resubmitted on refund edits while new non-expense links stay rejected; exact tag/tagId list and daily-summary filters compare decoded tag values. New `review-transaction-regressions.test.ts` (11 tests) failed 7 before; finding-08 rework reproduced and fixed the resubmission failure while preserving the existing `financial-planning-refunds` contract.
- R7.4 iOS: `isUnclassifiedForFunds` excludes confirmed allocated income and admits nil/false expired flags; local refund guard uses the loaded baseline so newly flagged or link-cleared refunds fail before any PATCH while legacy already-unlinked refunds stay editable. Tests extended in `PlanEditingTests.swift` and `LedgerBillEditingTests.swift`; Swift compilation/tests were not run because no local toolchain exists (static review only).
- R7.5 Gates: focused 15 files/368 tests passed; complete server **1,674/1,674**, shared **405/405**, server build/typecheck/lint, shared build/typecheck/lint all passed. Independent read-only review flagged the two reused-id purpose gaps and an iOS README drift; all were addressed and re-verified. Specs (`backend/index.md`, `financial-execution.md`, `statistics-window.md`, `frontend/ios-client.md`) and iOS README updated; no deployment or GitHub push was done.
