# Design: daily reminder → assistant result

## Behavior gap and change boundary

The user wants the existing local daily-review notification to open its actual AI result, without a separate composer request. The notification receipt, frozen ledger day, persisted outbox and read-only server generation already exist. The remaining candidate gap is navigation/launch lifetime when the Assistant list is covered by a pushed conversation; source inspection alone is not proof of a physical-device failure.

Keep all date/request/account ownership in `DailyReminderStore` and inference/reconciliation in `AssistantStore.launchDailyReview`. Do not add a second summary API, scheduling service or ledger calculation.

## Proposed minimal navigation ownership

1. Keep `NativeNotificationDelegate` → `DailyReminderStore.receive` and the existing native presentation queue.
2. Make the Assistant navigation container the stable owner of daily launch work. The work must not be attached only to its conversation-list destination, which can disappear behind a chat.
3. Use explicit, account-owned navigation destination state so a current notification can replace an unrelated visible chat with the correct review conversation. Ordinary manual conversation opening continues through the same destination path.
4. Capture the active launch presentation identity before asynchronous work and verify it before publishing the navigation result. A newer tap, tab departure or manual destination change must not let an older completion steal the screen. This does not discard the owning conversation's result.
5. Reuse the existing store's serialized daily launch and durable checkpoint chain unchanged unless a regression test demonstrates a necessary local correction. Do not open a chat early in a way that races `open()` against `reconcileDailyConversation` read tickets.
6. Preserve existing progress/errors/streaming cards in the destination; if preparation currently leaves no visible state, expose a small current-review preparation indicator, not a new page design.

A small typed navigation/launch state may live in the existing Assistant source file to expose deterministic transitions to XCTest. It is not a generic navigation framework. Moving the Assistant NavigationStack from the App shell into its stable Assistant container is acceptable only together with the App integration change, and must preserve tab behavior, toolbar placement and other chat entry points.

## Data flow and invariants

- Input: `AssistantLaunchIntent` with immutable API identity, logical owner/day ID, date, zone, request ID, optional original conversation and per-tap presentation ID.
- Side effects: only the established conversation creation/read-only daily-review POST when the recorded tap permits it; recovery GETs use the existing generation identity.
- Output: one correct assistant conversation destination. Current-thread subscription ownership remains in `AssistantChatView` / `AssistantStore.open/leave`.
- Repeated taps: new navigation presentation can reopen the same day; the frozen request/conversation prevents a new model generation.
- Delayed taps: use the delivered occurrence's Shanghai ledger day, not `Date()` at view appearance.
- Account replacement: old callbacks cannot publish a navigation result or checkpoint into the new owner.
- Modal busy state: retain existing FIFO presentation gates; never dismiss a visible editor just to show a review.

## Expected source scopes

- `clients/ios/Jizhang/Features/Assistant/AssistantView.swift`: stable navigation and launch lifetime, explicit destination ownership/progress if required.
- `clients/ios/Jizhang/App/JizhangApp.swift`: integrate the Assistant-owned navigation container, without changing other tab/presentation behavior.
- `clients/ios/Jizhang/Features/Assistant/AssistantStore.swift`: conditional only if failing regression proves a launch-to-result ownership defect; existing request/endpoint/checkpoint semantics must remain.
- `clients/ios/JizhangTests/AssistantDailyReviewNavigationTests.swift`: new focused state/hosted reminder test sources; the real MainTabView is internal for this test's production integration. Older manual creation/capability callbacks also carry the current navigation revision so they cannot displace a newer reminder.
- Existing `AssistantWorkspaceTests.swift`, `DailyReminderTests.swift`, and `NativePresentationGateTests.swift`: retained unchanged as required native regressions. `ScreenPreviewTests.swift` mounts the Assistant's self-owned stack directly while other previews keep their default wrapper.
- `clients/ios/README.md` and `.trellis/spec/frontend/ios-client.md`: record the verified behavior and validation limits.
- New Swift sources/tests, if truly needed, require the existing generator and the corresponding `project.pbxproj` diff. Prefer the existing files for this scoped change.

## Compatibility / rollback

No server contract, migration, dependency, entitlement or notification payload change. Native iOS 17 / Swift 5 compatibility remains. Roll back only this feature's iOS diff; leave reminder preferences, server conversations and outbox data intact. Do not erase an uncertain generation or produce a fresh request as a repair shortcut.

## Deferred operational validation

No source push, macOS CI dispatch, real Provider call, production mutation or signed-device installation is authorized by this planning turn. Record local/static vs mock/native build/device evidence separately. In-device notification delivery and OS authorization require later signed-device verification.
