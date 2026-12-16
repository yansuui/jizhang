# Functional review · 15 December 2026

The four highest priorities are an incorrect account after CSV import, stale fund purposes after reimport, lost transaction times on Android, and the existing Android salary incompatibility. The tests below use synthetic records. The observations describe the source at main `ea9474c` and the initial local changes. They do not establish the state of a deployed server.

## Evidence and scope

| Check | Result |
| --- | --- |
| Shared build, workspace type checks and lint | Passed using Node 24.14.0 and pnpm 10.12.2 |
| Workspace tests | Shared 405/405, server 1,584/1,584 |
| Android offline Gradle checks | 589 JVM tests passed, none skipped. Debug lint reported 0 errors and 43 warnings. |
| Focused verification | In-memory SQLite, Fastify route injection, compiled Android editor helpers on JDK 17, and synthetic provider streams |
| Outside verification | No real accounts or providers, deployment, device interaction or iOS compilation. Independent HarmonyOS and cutout components were outside the sample. |

There are 16 findings grouped by failure mode. P1 covers potential misstatement of finances, loss of transaction time and a blocked core workflow. P2 covers failed operations, incorrect labels or filters and inconsistent state. P3 covers less common formatting and transport cases. These are suggested priorities. Items 13 and 15 concern the local Responses adapter. Item 16 also affects the local path but the underlying line reader already exists in HEAD. The other items concern existing code. Item 04 is already in the Android inventory.

Paths below use `packages/server/src/services/` for TypeScript services, `clients/android/app/src/main/java/com/yansuu1/jizhang/` for Kotlin, and `clients/ios/Jizhang/Features/` for Swift. See [native traces](native.md), [stream traces](stream.md) and [reproduction notes](reproduction.md).

## P1 · Financial records and core entry

### 01 · CSV can silently move money to the wrong account or category

Create debit and credit accounts both named Card, and an income category named 餐饮 matching the built-in expense category. Record ¥100 income in the second account. Export, purge the synthetic transaction, then import the unchanged CSV. The import reported one inserted row. The debit and credit account balances went from ¥0 and ¥100 to ¥100 and ¥0. Total funds stayed equal. The imported income referenced the expense category. Regular entry rejects this type mismatch.

`portability-service.ts:329–343,484–499,568–583,622–626` writes names and chooses the first matching row without checking category type. Compare `transaction-service.ts:387–404`. Preserve a uniquely identified account and a compatible category, or report the ambiguity before committing. The transfer importer uses the same first-match approach at `portability-service.ts:703–709`. The demonstrated balance change used a transaction CSV.

### 02 · A blank purpose in a CSV can inherit a purged transaction’s later assignment

Export a ¥100 expense with an empty fund purpose. Set the bill to growth, permanently delete it, then import that original CSV. Both single and bulk purge left the reimported expense assigned to growth. The growth balance was −¥100 with zero unassigned bills. The file supplies no evidence for that assignment, so the expense should remain unassigned.

`transaction-service.ts:1087–1100,1136–1154` leaves the current purpose keyed by ID. `portability-service.ts:99–102,659–667` skips writing a blank purpose. The join in `financial-fund-summary.ts:42,111–118` then pulls in the old value. Preserve history separately from the current assignment when an ID is reused.

### 03 · Editing only a note on Android can remove a bill from a rolling report

With Asia/Shanghai selected, the compiled editor converted 15 November 2026 18:30 to 00:00. For the 30-day window ending on 15 December 2026 at noon, submitting that payload took the expense total from ¥100 to ¥0. The bill still existed. An unrelated edit should retain the exact timestamp.

See `ui/TransactionEditorHelper.kt:90,145`, `ui/format.kt:29–37`, `transaction-service.ts:814–815,921–931` and `packages/shared/src/stats-window.ts:417–423`. Retain the original instant or omit the field when the calendar date is unchanged.

### 04 · Android's 记工资 form cannot create a salary against the current server

A fresh template-based request from the form with an operation ID returned HTTP 410 `FEATURE_RETIRED` and created zero salary rows. Successful historical operations can still replay. The new request must include `contractVersion=1` and `expectedFundConfigRevision` and omit `templateId`. Verify exactly one creation and a safe retry. See `ui/SalarySheet.kt:596–631`, `salary-service.ts:306–329,352–355`, `clients/android/README.md:303,308` and the regression at `packages/server/test/salary-operation-replay-regression.test.ts:255–275`.

## P2 · Editing, classification and assistant behavior

| ID | Reproduction and result | Expected outcome and source |
| --- | --- | --- |
| 05 | Export a joy or essentials expense, purge it, then import. The preserved event already owns revision 1. SQLite rejected the insert and rolled back both rows of a two-row file. | Permit an unmodified export to return after purge while preserving audit history. See `portability-service.ts:659–674`, `financial-purpose-store.ts:182–202` and `packages/server/src/db/migrations/019-financial-execution.ts:180–195`. |
| 06 | Delete `New York` with Android when `New+York` also exists. Java encodes the space as a plus. The route returned 200 and removed the latter tag from the other bill. A literal trailing percent in `折扣50%` triggered a second decode error. | Delete precisely the selected name. Encode a path segment and rely on the router's decoding. See `ui/ManageTab.kt:354–362`, `repo/AdminRepository.kt:83–85` and `packages/server/src/routes/master-data.ts:208–215`. |
| 07 | Allocate ¥100 ordinary income across four purposes, then edit it to ¥200. The four-purpose summary correctly excluded the stale credit and marked ¥200 unassigned. The list and detail still returned `fundIncomeAllocated=true`. iOS detail shows 已确认 and hides its allocate button. | Show re-confirmation where the saved allocation has expired. An explicit allocation with the new source restored ¥200. The plan page provides a separate route. See `transaction-service.ts:114,126,970–1002`, `financial-fund-summary.ts:79–103` and `Bills/LedgerBillDetailCard.swift:192–198,297–305`. |
| 08 | Link a ¥30 refund to a ¥100 expense, then convert the original to ordinary income. The refund still points to the income. Saving the refund with its existing links now fails validation even after a note-only edit. | Reject the incompatible conversion or resolve affected links with an explicit policy. See `transaction-service.ts:438,452–478,939–945`. Both editors resubmit links in `ui/TransactionEditorHelper.kt:137–152` and `Bills/LedgerBillEditingModels.swift:156–162`. |
| 09 | With one allocated ordinary income and one unassigned expense, the server counted one unassigned bill. Applying the iOS unclassified list predicate to that response finds both. A refreshed list can prompt the user to allocate the same income again. | Count only pending items. The existing source-token check prevents duplicate funding. Coordinate with 07 so stale allocations stay recoverable. See `Plan/LedgerUnclassifiedBills.swift:77,107,178,212–215` and `financial-fund-income-allocation.ts:164–165,183–185`. |
| 10 | In iOS, edit ordinary income and enable 这是退款 with no original selected. An edit snapshot satisfies the guard even though the links are empty. The server accepted this payload and assigned the refund by ratio. | Enforce the iOS rule before submitting a newly converted refund. Keep compatibility with legacy imports and other clients. See `Bills/LedgerBillEditingModels.swift:153,295–305,320–328` and `clients/ios/README.md:105`. |
| 11 | Rename 差旅 to 出差 through the hierarchy API. The linked bill kept 差旅 and the stable tag ID found zero bills. Separately, after flat rename, reusing the old name on a new bill failed to add it back to the hierarchy because the new name still owns the old ID. | Keep the catalogue and linked bills consistent. See `tag-catalog-service.ts:25–36,59–69`, `master-data-service.ts:528–552` and `packages/server/src/routes/master-data.ts:180–183,196–205`. |
| 12 | Save separate bills with tags `work` and `WORK`. Each tag had count 1 but filtering by either exact ID matched both. A tag containing a double quote matched zero of its one bill. Daily summaries use the same predicate. | Compare decoded tag values by exact identity. `transaction-service.ts:1239–1252,1327` uses LIKE against serialized JSON. This concerns exact tag filters, separate from fuzzy search. |
| 13 | A final-answer stream carrying a single JSON envelope followed by an explanatory line failed with `ASSISTANT_STREAM_BOUNDS`. The same text succeeded when unphased or sent as a completed snapshot. | Apply the agreed single-object recovery consistently while rejecting multiple objects. See `ai-responses-stream.ts:331–343,371–375` and `assistant-stream-tokenizer.ts:241–243`. |

## P3 · Less common inputs

| ID | Reproduction and result | Expected outcome and source |
| --- | --- | --- |
| 14 | A tag containing a literal pipe, such as A&#124;B, became two tags after CSV export and import. | Preserve the single tag during a round trip. See `portability-service.ts:341,592–595` and `tags.ts:25–41`. |
| 15 | A streamed plain reply starting with `[Summary]` or a Markdown link failed. A word before the heading made it succeed. | Accept plain prose while rejecting actual JSON arrays. See `ai-responses-stream.ts:83–89` and `assistant-envelope-recovery.ts:167–178,213–215`. |
| 16 | A complete SSE event separated by CR alone timed out on an open source and failed on a closed source. LF and CRLF succeeded. | Handle all three line endings. See `ai-provider-service.ts:615–620,643–649,795–798`. |

## Controls and next decisions

A ¥100 ordinary expense and ¥30 refund produced ¥100 gross spending, ¥30 income and a −¥70 balance change. The summary deliberately excludes invalidated allocations. Neither behavior is counted as a defect. The streaming probes found failed replies and did not establish incorrect ledger writes.

Prioritize the P1 cases with regression checks that inspect individual account balances, original timestamps and current fund assignments. A repair should preserve audit history and avoid guessing between same-name entities. Resolve how to present ambiguous imports and edits to a linked original before changing the UI. The selected work for this task is limited to findings 15 and 16.

## Selected fixes completed

The Responses adapter now keeps Chinese and English headings, multiple bracketed phrases and Markdown links as ordinary message text. It still rejects complete JSON arrays, bracket text with embedded objects, unfinished array labels and non-object scalar envelopes. The shared Chat and Responses SSE reader processes CR immediately and suppresses a following LF, even across reads. Native completion works while the source stays open. Chat still requires both `stop` and `[DONE]`.

Final verification passed the focused stream, recovery, generation and route tests (201 tests), the full shared and server suites (405 and 1,620 tests), workspace lint and typecheck, and a synthetic 1,964-stream delimiter and byte-split matrix. Shared recovery now makes the same bracket decision as the adapter so final-turn persistence preserves the streamed text. No live provider, real ledger or device was used. Findings 01–14 remain review observations without fixes in this task, except finding 13, which was completed in the 2026-12-16 follow-up below.

## Finding 13 follow-up completed (2026-12-16)

The user asked to complete finding 13. In an explicit `final_answer`, the adapter now feeds the strict tokenizer only the first balanced JSON object (plus trailing JSON whilespace) while the object streams incrementally as before; the first non-whilespace character after its closing brace starts a plain-prose tail that is never emitted. At native completion the whole selected text must satisfy the same single-envelope recovery rules as the buffered path (no extra brace, second object or fence tail) and the recovered object must equal exactly the streamed object, so no repair can rewrite public message text. Second objects, closing or second fences and brace-bearing tails fail with only the already-emitted object text retained; unphased and completed-only delivery, Chat, and wrappers with a leading explanation are unchanged.

Regressions in `ai-responses-stream.test.ts` cover one delta, split deltas, done-only text, messages containing brace/backslash characters, and streaming before completion; `assistant-stream-routes.test.ts` verifies one ordinary answer with zero pending actions and zero ledger transactions, a tool-call suffix becoming one pending card without ledger writes, and two adjacent objects failing the generation. The new unit regressions failed 13 times against the pre-fix adapter before passing (88 unit tests, 71 route tests). No live provider, real ledger or device was used.

## Remaining non-Android findings completed (2026-12-16)

The user asked to fix the remaining findings without changing Android. Findings **01, 02, 05, 06 (server part only), 07, 08, 09, 10, 11, 12 and 14** are now fixed in the shared working tree; findings **03 and 04 remain Android-only**, and the Android space-vs-plus half of 06 still requires the Android client change.

- **CSV portability (01, 02, 05, 14):** categories resolve by normalised row type; ambiguous live account namesakes, or duplicate live categories of the required type, reject the whole file with the line number (including transfers). Fresh empty-purpose imports have no purpose fact (rev0/`unresolved`); a reused id's old purpose is cleared to `null`/`unresolved` at the historical revision floor (dropping a previous explicit latch) and non-empty imports continue above the floor, so later purpose writes never collide with retained fund-purpose or bill-purpose audit events. Tags escape `\` and `|`, preserving `A|B` while old unescaped files keep their previous meaning.
- **Tag catalogue and route (11, 06 server):** hierarchy renames rewrite live bills' tag spellings in the same transaction, preserve stable ids and reject conflict before writing; reusing an old name after rename gets a fresh identity when the derived id is taken. The delete-tag route relies on Fastify's single decode, so literal `%` works; literal `%20`/`%2B` and canonical encoding work. Old Android requests that turn a space into `+` stay ambiguous server-side and still need the Android endpoint fix.
- **Transaction and funds (07, 08, 12):** source-fact edits invalidate active income allocations while note/tag edits preserve them; list/detail DTOs share the summary's source-token/target validation so stale active rows never report confirmed, and explicit reallocation still works. Converting a linked original to income stays valid (200) and keeps links for the refund review's `not-expense` state; existing invalid links may be resubmitted on a refund edit, while new links still require live non-refund expenses and links can be removed/replaced. Exact tag filters and daily summaries compare decoded tag values case-sensitively via `json_each`, including hierarchy children and quotes/backslashes.
- **iOS (09, 10):** unclassified rows exclude allocated ordinary income and include nil/false flags when an allocation expires; `body` now requires a link for new/newly-flagged refunds and when clearing a linked refund's links, while a legacy already-unlinked refund remains editable. The detail card automatically shows the unconfirmed state once the server omits the marker. Swift was inspected statically only; no local Swift toolchain was available.

Independent review then found two reused-id purpose gaps (a later bill-purpose override conflicting with old rev1 events after a non-override reimport; and an inherited explicit fund-purpose latch after cleared-then-purged reimport). New regressions for both, plus the fresh-empty guard and corrected 02 expectations, failed **4/17** against the pre-follow-up sources and passed **17/17** after the fix. Verification used in-memory SQLite/Fastify and synthetic inputs only. Before-fix failures: CSV 11/14 initially and 4/17 on the review follow-up, tag 3/3, transaction 7/10 then finding-08 rework 1/11; after all fixes the focused 15 files passed 368 tests, the full server suite passed **1,674/1,674**, shared passed **405/405**, and shared build/typecheck, server build/typecheck/lint, shared typecheck/lint passed. No production server, real ledger, real provider or device was used, and no backend deployment was made for this batch.
