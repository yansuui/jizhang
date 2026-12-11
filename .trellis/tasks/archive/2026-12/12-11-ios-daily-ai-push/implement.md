# Implementation plan: daily reminder result navigation

## Ordered work

- [x] User approved the final iOS-only summary with `好`; `task.py start` activated this task.
- [x] Re-read final artifacts/specs, affected files and generator; verified clean source baseline.
- [x] Added nine navigation-state test sources and one hosted reminder A -> B -> repeated A integration test source.
- [x] Established the list-level launch/source ownership gap with a failing structural check; no physical failure is claimed.
- [x] Moved launch and initial reads to the stable Assistant NavigationStack, added owned explicit path/preparation state and integrated the shell. Existing inference/outbox and modal gates unchanged.
- [x] Executed the synthetic MainTabView A -> B -> repeated A fixture on the iPhone SE 3 simulator; its 18.511-second test passed and the exported dated-result screenshot was inspected.
- [x] Added assertions for current/late/manual/back/departure receipt ownership, original dates, no repeated POST and zero ledgerRevision writes; retained existing daily regressions.
- [x] Updated iOS inventory/code-spec and recorded exact local evidence in `verification.md`.
- [x] Reviewed the complete code/project diff; passed deterministic project regeneration, source/membership/plist checks and `git diff --check`.
- [x] User authorized commit/push and GitHub IPA build; source 2e0a64f was pushed, run48727398539/build50 passed 307 XCTest/0 failures and Release app+widget compilation; IPA/source/SHA/plist/arm64 checks passed on Windows.
- [ ] Signed-device permission/notification/lock-screen/cold-start/live-Provider acceptance and installation remain separate later work; no production or phone operation in this delivery.

## Local validation commands

```powershell
git diff --check
python clients/ios/scripts/generate_project.py
```

Run the generator only if Swift membership changes or a project-consistency check is needed; inspect its generated diff and do not overwrite concurrent project edits. Read generator behavior first. Any generated project change belongs to the same source change.

Windows does not run native XCTest. On an authorized Mac/macOS CI runner, execute focused suites first:

```sh
xcodebuild -project clients/ios/Jizhang.xcodeproj -scheme Jizhang -configuration Debug \
  -destination 'platform=iOS Simulator,id=<verified-simulator-id>' \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO \
  -only-testing:JizhangTests/AssistantDailyReviewNavigationTests \
  -only-testing:JizhangTests/DailyReminderTests \
  -only-testing:JizhangTests/AssistantWorkspaceTests \
  -only-testing:JizhangTests/NativePresentationGateTests test
```

Use the project's simulator selector and actual runner ID rather than an assumed device. Include the focused preview/integration test added for the final navigation path. Release app+widget compilation/unsigned IPA and signed-device notification interaction are separate later gates; do not run `.github/workflows/ios.yml` or push source without authorization.

## Regression / acceptance matrix

| Case | Expected |
|---|---|
| First review tap from Home/Bills | Opens exact review conversation and existing generation path |
| Review tap while another assistant chat is pushed | Replaces visible destination with the correct review; no manual list tap |
| Already-generated / duplicate notification | Original conversation/result, zero additional model POST |
| A response arrives after B tap/manual chat change | A result retained in A, current destination remains B/current choice |
| Next-day tap | Delivered occurrence's frozen ledger date |
| Cold start with real tap | Waits for matching session and presentation, then opens result |
| Ordinary startup/foreground notification display | No new inference |
| Modal editor currently visible | Queued review waits; visible sheet not torn down |
| API replacement/logout | Old launch/checkpoint/destination rejected |
| Network/Provider/unsupported service failure | Safe existing error/recovery, frozen request, no fabricated success |

## Risky / rollback points

- `AssistantView.swift` navigation and `JizhangApp.swift` integration must land together; avoid nested NavigationStacks and preserve existing toolbar/history behavior.
- Never acknowledge the business result merely because the Assistant tab became visible.
- Do not race visible-chat reads with daily reconciliation; keep per-thread mutation tickets.
- Do not broaden into remote push, server changes, additional UI entry points or financial recomputation.
- Complete final review and available checks before claiming implementation done; document unexecuted native/device checks explicitly.
