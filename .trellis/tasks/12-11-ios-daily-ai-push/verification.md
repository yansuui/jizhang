# Daily-review reminder result navigation — validation record

## Status / scope

2026-12-11. The user approved the final iOS-only plan in a subsequent message (`好`).
Source implementation and available Windows checks are complete; native compilation and
acceptance are **pending**, not passed. The task remains `in_progress` and is not archived.
No code commit/push, cloud build, production deployment, actual Provider request, real
notification delivery or phone installation was performed.

Base: `main`, `073ee6821a3ce73f39aaa742478345273d8c4026`.
The worktree was clean before this task's planning files. Source changes remain uncommitted.

## Implemented change boundary

- `AssistantView.swift`: owns the one Assistant NavigationStack; the daily launch task and
  initial read-only capability/list loads are on that stable container, not the pushed-away
  list. One explicit conversation path opens the dated review result. The preparation state
  shows the frozen date. Exact pending tap/API identity and manual-navigation revisions reject
  late result navigation after a newer reminder, manual chat/back navigation or departure.
- `JizhangApp.swift`: removes only the Assistant tab's former outer NavigationStack. The
  other tabs and existing native-presentation gates are unchanged. `MainTabView` is internal
  instead of private so the new XCTest can host the actual production tab integration.
- `AssistantDailyReviewNavigationTests.swift`: nine navigation state cases plus one hosted
  MainTabView scenario: notification A -> its chat -> notification B while A is pushed ->
  repeated A. It uses isolated UserDefaults/outbox, a synthetic notification center and an
  intercepted example-host API. It asserts the two original dates, only two conversation
  creations/two daily-review POSTs and zero ledgerRevision changes. The chat's workspace GET
  signals its destination task, not actual OS delivery. This test source has **not run**.
- `ScreenPreviewTests.swift`: mounts the now self-navigating Assistant without another stack;
  all other previews retain the original default wrapper.
- The generated Xcode project includes the added XCTest source. The README and iOS code-spec
  record the new ownership rule and the source/native/device boundary.

No changes to `AssistantStore`, `DailyReminderStore`, notification payload/scheduling,
server endpoints, Android, monetary calculations, dependencies or entitlements.

## Checks actually executed on Windows

| Check | Result / meaning |
|---|---|
| Baseline source ownership check | Failed intentionally: no self-owned Assistant NavigationStack; launch was attached to the list. This is source-structure evidence, **not a reproduced phone failure** |
| Final navigation source contracts | Passed: one stable stack launch task, exact pending receipt/API guards, current manual revision checks, no old item binding and no outer nested Assistant stack |
| `python clients/ios/scripts/generate_project.py`, twice | Passed: 79 application, 7 shared, 5 widget and 25 test Swift files; second project SHA-256 identical to first |
| New test membership | Passed: single source reference and its build ID in the XCTest sources phase |
| Test source inventory / whitespace | Passed: 10 uniquely named added XCTest methods, hosted reminder assertions and no trailing whitespace in the new file; **not test execution** |
| Native scheme / plist parsing | Passed: XML scheme and five app/widget plist documents parse |
| `git diff --check` | Passed after final source/docs changes |
| Complete source/project diff review | Done; scope limited to the iOS files, necessary iOS spec and this task record |
| Tool discovery | `swift`, `swiftc` and `xcodebuild` all unavailable on this Windows workstation |

## Native / device checks not executed

- Swift type-check, focused XCTest suites or Release app/widget compilation.
- Review of the new simulator screenshot attachment, or a new unsigned IPA.
- Signed iPhone notification permission/delivery, lock-screen/closed-app tap and session restoration.
- Real Provider / live-ledger daily summaries, next-day delivered-notification taps and failure recovery.

Do not re-use an old IPA or a past successful 297-test run as evidence for these changes.
A later authorized macOS run should execute `AssistantDailyReviewNavigationTests` and the
existing DailyReminder/AssistantWorkspace/NativePresentationGate regressions, plus the
updated compact conversation preview. Keep simulator and signed-device outcomes separate.

## Acceptance mapping

- AC1–AC2: stable result navigation and date-specific preparation implemented; hosted UI
  test and existing result-card path are ready, native execution pending.
- AC3: original store/outbox deduplication unchanged; repeated-tap integration asserts no
  additional inference, native execution pending.
- AC4: current receipt/manual revision and API guards covered by new state test sources;
  runtime/native verification pending.
- AC5–AC6: original delivered-day, safe error/retry, reminder settings and no-startup-inference
  contracts retained; existing regressions and signed-device checks still need to run.

No acceptance item is marked runtime-verified solely from these static checks.

## Authorized GitHub build follow-up

The user subsequently explicitly requested GitHub push and IPA build. This authorizes
committing this task's reviewed iOS changes/docs, a normal push to the existing
`yansuui/jizhang` main branch, the existing iOS macOS workflow and downloading/verifying
the successful artifact. It does not authorize production deployment, live Provider/ledger
operations, real notification sending or phone installation.

Preflight: existing GitHub CLI login is active; origin/main equals the local source baseline
(0 ahead / 0 behind). Git's default proxy could not connect; a one-command override through
the already-running Linker endpoint `127.0.0.1:7890` fetched the remote successfully, without
changing saved proxy settings. The repository is already PUBLIC; no repository setting was
changed. Only the iOS workflow matches this change's paths; Android/backend workflow paths
and the production environment are unaffected. Native results and artifact identifiers
will be recorded only after the corresponding run exists and succeeds.

## Finish-work boundary

The available local check gate passed, but the native quality gate is not established and
current-task code is uncommitted. Per finish-work sanity checks, no archive/journal auto-commit
was run. Continue at the native verification / Phase 3.4 gate when authorized; do not
silently push source or activate real notifications to close this task.
