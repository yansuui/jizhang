# Research: Native transaction and salary entry

- Query: Can native editors safely post new salaries, preserve existing timestamps and enforce refund links?
- Scope: Internal review of Android and iOS source, project contracts, and Fastify write paths.
- Date: 2026-12-15

## Findings

Paths for Android UI files below start at `clients/android/app/src/main/java/com/yansuu1/jizhang/ui/`. iOS bill files start at `clients/ios/Jizhang/Features/Bills/`. Server service files start at `packages/server/src/services/`.

### P1 · Android cannot add a new salary against this API

1. Open the income editor and tap 记工资. Use a valid account, date, positive amount and an available default template. Save a fresh salary. The expected result is a new salary record and a fund allocation.
2. `TransactionEditSheet.kt:817` and `MainShell.kt:446` expose the action. `SalarySheet.kt:560–569,596–631` requires a template and sends the amount, date, account, note and template ID. `SalaryOperationReplay.kt:22–29` only adds the operation ID. `financial-planning-config.ts:101` advertises salary idempotency, which passes the Android capability check.
3. `salary-service.ts:33–36,306–329` rejects a fresh keyed request lacking `contractVersion: 1` with HTTP 410 `FEATURE_RETIRED`. The new writer also requires `expectedFundConfigRevision` and rejects `templateId` at lines 352–355. An already committed legacy operation can still replay. A ledger lacking an available default template gets blocked by the form earlier.
4. `clients/android/README.md:303,308` already documents the incompatibility. `packages/server/test/salary-operation-replay-regression.test.ts:255–275` asserts 410 for a fresh keyed legacy payload. Verify a new Android submission against a test ledger and check that exactly one salary is created, including after retry.

### P1 · Android silently replaces an existing transaction time with midnight

1. In Asia/Shanghai, save a 2026-11-15 18:30 expense in iOS (`LedgerTransactionEditor.swift:107–108`). On Android edit only its note and save. The timestamp should remain identical to the previous millisecond value.
2. `TransactionEditSheet.kt:394,605–609,704` loads the transaction and builds a full PATCH. `TransactionEditorHelper.kt:79–97,137–145` only retains the formatted date, then serializes it again. `format.kt:29–37` formats and parses yyyy-MM-dd in the local time zone, resulting in 2026-11-15 00:00. `transaction-service.ts:814–815,921–931` persists that supplied value and would retain the existing one if the field were omitted.
3. This can change real reports. At 2026-12-15 12:00 +08 the last-30-days window begins at 2026-11-15 12:00 +08. The original expense qualifies and the rewritten expense falls outside it. See `packages/shared/src/stats-window.ts:417–423` and `stats-service.ts:199–203,259`. Only the time changes in this example.
4. `clients/android/app/src/test/java/com/yansuu1/jizhang/ui/TransactionEditorNetworkContractTest.kt:88,111` starts at midnight and compares calendar text. A regression case should use a non-midnight source, check the exact timestamp after a note-only edit and exercise the rolling cutoff.

### P2 · iOS can convert ordinary income to a refund without an original expense

1. Edit an existing unallocated ordinary income. Enable 这是退款 and leave the expense picker empty. Tap 保存. The iOS contract requires a local validation error and zero mutation requests (`clients/ios/README.md:105` and `.trellis/spec/frontend/ios-client.md:34`).
2. `LedgerTransactionEditor.swift:129–145` exposes the toggle. `LedgerBillEditingModels.swift:235–253,295–305,320–328` loads a snapshot for every edit, changes the flag and passes the snapshot into the body. At line 153 any non-nil snapshot satisfies the link check. Lines 161–162 then send an empty array.
3. `transaction-service.ts:452–453,857–865,939–945,1000–1001` accepts empty links, stores the refund and invokes automatic allocation. This is an iOS editor contract issue. The shared API intentionally supports unlinked refunds for other workflows (`clients/android/README.md:254`). Preserve compatibility for already unlinked imported refunds when testing a fix.
4. `clients/ios/JizhangTests/LedgerBillEditingTests.swift:116–140,301–350` covers an existing linked refund and new drafts. Add a transition from plain income with a loaded snapshot to an unlinked refund and assert the editor stays editable with no PATCH.

## Related specs and references

- `.trellis/spec/frontend/ios-client.md` defines iOS bill editing and refund behavior.
- `.trellis/spec/backend/statistics-window.md` defines the rolling window and exact category totals.
- `clients/android/README.md` entries L04.05, L04.07, S01.02 and B02.03 identify the relevant Android flows.
- No external references or third-party services were needed.

## Caveats / Not Found

The source review used synthetic scenarios. Subsequent [isolated probes](reproduction.md) exercised the Android editor helper on the JVM, the server's salary rejection, the rolling report and the server response to the iOS request shape. The Swift path remains source-only. The salary issue is an existing documented gap. The Android date example assumes both devices use Asia/Shanghai. No device, production server or personal ledger was used.
