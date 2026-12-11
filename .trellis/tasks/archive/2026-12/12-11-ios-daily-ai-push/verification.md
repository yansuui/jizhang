# Daily-review reminder result navigation — build and delivery verification

## Result

**READY_FOR_LOCAL_INSTALL**. The user approved the iOS-only feature and subsequently
explicitly requested GitHub push and IPA build. Source was normally pushed to the existing
PUBLIC `yansuui/jizhang` main branch. The matching native run succeeded, the unsigned IPA
was downloaded and independently verified on Windows. No phone installation, production
deployment, live Provider/ledger operation or real notification sending was performed.

## Exact source and native build

- Initial local base: `073ee6821a3ce73f39aaa742478345273d8c4026` (`main`).
- App/test source commit: `2e0a64f3e4e10a81eb08acd5174391b07636e358`
  (`fix(ios): open daily review results from reminders`). Remote main SHA was checked after push.
- [iOS build #50 / run 48727398539](https://github.com/yansuui/jizhang/actions/runs/48727398539)
  was triggered by that push; no duplicate dispatch or rerun was needed.
- Xcode **16.4 / 16F6**, `macos-15-intel`, iPhone SE (3rd generation) simulator.
- **307 XCTest cases, 0 failures**; new `AssistantDailyReviewNavigationTests`: **10 cases,
  0 failures**. The hosted A -> B -> repeated A result-navigation case passed in 18.511 s.
- Native log confirms `TEST SUCCEEDED` and Release `BUILD SUCCEEDED`; app + embedded
  WidgetKit extension, device arm64 checks, packaging and both artifact uploads succeeded.
- The build job took 21m29s. Existing pinned Actions emitted a non-blocking Node.js 20
  deprecation/forced-Node.js-24 warning; no workflow or dependency change was needed.

Log evidence: `clients/ios/build/logs/ios-48727398539.log` (terminal control sequences
removed before inspection): new suite lines 2260–2289, total 307/0 at 3025–3027,
`TEST SUCCEEDED` at 3035, `BUILD SUCCEEDED` at 4099. The first raw log request was refused
by the CLI's escape-sequence guard; the subsequent file capture stripped ANSI/control data
instead of displaying or interpreting it.

## Local IPA and integrity

- File: `clients/ios/build/downloads/48727398539/Jizhang-unsigned.ipa`.
- Size: **4,080,656 bytes**.
- SHA-256: `987b187750c480e4d23531c800248b937f9bddd0cf7e662d0b6afbff499472ff`.
- `SHA256SUMS.txt`, downloaded metadata and independent SHA computation agree.
- `build-metadata.json.commit` equals the run head SHA and the intended source commit;
  `runId=48727398539`, version **0.1.0**, build **50**, minimum iOS **17.0**.
- Main bundle: `com.yansuu1.jizhang.ios`, platform `iPhoneOS`.
- Embedded bundle: `com.yansuu1.jizhang.ios.widgets`, package `XPC!`, extension point
  `com.apple.widgetkit-extension`; same version/build as the app.
- ZIP integrity/traversal checks passed; both Mach-O headers are arm64. No embedded
  mobile provisioning profile is present. Signing is disabled in CI; this is an unsigned
  device IPA that still needs local Sideloadly signing.

`clients/ios/scripts/download-ipa.ps1` checked successful run, artifact SHA and source
commit. The skill's `verify_ipa.py` plus an independent ZIP/plist/Mach-O check confirmed
package structure. These checks do not prove signing, installation or physical delivery.

## Actual visual / navigation verification

The exported simulator attachments were inspected:

- `previews/9F2BB4FB-F339-439E-94B4-6C425152397A.png`: actual MainTabView hosted fixture
  after A -> B -> repeated A. The AI Assistant tab is selected, navigation title is the
  original **2026-12-09** review, its read-only result shows income 50 / expense 36 /
  balance 14, category/account evidence and the explicitly labelled synthetic AI answer.
- `previews/A2D9E1C4-5B97-4096-8A2B-BD4BC16353F2.png`: updated compact conversation-list
  preview mounts the Assistant's one self-owned stack and retains the normal list/history.

These are synthetic API/notification fixtures and real simulator renders, not actual
financial data, a real Provider answer or a signed iPhone notification tap.

## Implemented boundary

- Assistant owns its stable NavigationStack, daily launch and initial read-only loads;
  its list can disappear behind a chat without owning/cancelling the review launch.
- Exact tap/API receipt and manual-navigation revisions prevent late results or old manual
  creations from stealing the current destination. Preparing a review displays its date.
- MainTabView integrates that container without a second Assistant stack. It is internal
  for the production-tab hosted regression test; other tabs/modal gates are unchanged.
- Existing store/outbox/date/idempotency/read-only generation paths were reused unchanged.
  Repeat-tap integration asserts exactly two original daily POSTs/two conversations and
  zero ledgerRevision writes; all new state tests and existing native regressions passed.
- No changes to Android/server code, notification scheduling/payload, dependencies,
  financial calculations or entitlements. No Bark/APNs or unattended daily inference.

## Earlier Windows evidence

The initial source-ownership check failed intentionally because the launch was attached
to the list; this was a structural regression signal, not a reproduced physical failure.
Final navigation contracts, new XCTest project membership, scheme + five plist documents
and `git diff --check` passed. Generator output was deterministic across two runs:
79 application / 7 shared / 5 widget / 25 test Swift files. Windows still has no Swift/Xcode;
all native results above are from the exact successful GitHub macOS run.

Git's saved/default proxy could not connect during preflight. A one-command override
through the already-running Linker `127.0.0.1:7890` fetched and pushed successfully,
without changing saved settings. Origin matched the base (0 ahead / 0 behind) before commit.
Only the iOS workflow matched the changed paths; no Android/backend workflow or deployment
was triggered by this feature push.

## Remaining / closeout

Signed-device notification permission/delivery, cold/locked app taps, actual Provider
responses and phone installation remain unverified and were not authorized by this build
request. Keep the existing bundle ID and sign locally to update the phone; do not equate
this IPA or simulator success with installation. No production data/environment was touched.

Follow-up delivery/documentation and archive/journal commits do not change any app/test/
project/workflow source from `2e0a64f`. The documentation-only work commit uses `[skip ci]`
to avoid another identical native build; source build #50 remains the artifact's identity.
The task is closed on implementation + native CI/package evidence, with signed-device/live
checks explicitly left as later follow-up work.
