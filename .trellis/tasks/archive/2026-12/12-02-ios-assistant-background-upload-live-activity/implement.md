# Implementation plan — iOS background image upload and Live Activity

## Ordered work

1. **Pure contracts and persistence**
   - Add shared `AssistantImageActivityAttributes` and a testable lifecycle/content-state reducer under `Shared/`.
   - Add an owner-scoped background-upload manifest/store in the app target: opaque submission UUID, task ID, account owner key, conversation ID, client request ID, state and body-file path only.
   - Add deterministic request-body file staging with file protection, backup exclusion, atomic create, bounded size and cleanup semantics.
   - Add XCTest for lifecycle transitions, owner isolation, outbox encode/decode, file cleanup and secret/PII-free Activity content.

2. **Background URLSession transport**
   - Add a stable-identifier `URLSessionConfiguration.background` transport with `uploadTask(with:fromFile:)`, initial same-origin/auth/cookie/CSRF headers, exact TLS host/port allowlist, final origin/path validation, bounded response buffering (background redirects are system-followed, not interceptable) and delegate completion handling.
   - Add best-effort upload progress callbacks and `recognizing` transition when request body transmission completes.
   - Implement taskDescription-to-manifest restoration, `getAllTasks` reconciliation, idempotent same-request recovery and background event completion-handler handoff.
   - Add unit tests for exact method/path/headers/body bytes, response size/type/origin validation (do not infer background redirect prevention from an injected ephemeral-session test), retry identity and stale-owner rejection.

3. **ActivityKit and widget extension**
   - Add `NSSupportsLiveActivities` to the app Info.plist.
   - Add `ActivityConfiguration` to the existing `JizhangWidgets` WidgetBundle; render generic states across Lock Screen and Dynamic Island regions, with a safe `jizhang://assistant` tap route.
   - Animate state/content transitions for at most two seconds; do not add a forever loop or timer-driven fake progress. Verify the Activity remains legible when animations are absent (including Always-On/background conditions).
   - Start activities only while foregrounded and only when `areActivitiesEnabled`; fail open to the upload path. Test reducer/status formatting/privacy and build the existing extension target.

4. **Application and Assistant integration**
   - Extend the existing `JizhangNotificationDelegate` to receive `handleEventsForBackgroundURLSession` and delegate to the coordinator without racing notification setup.
   - Integrate AppSession owner activation, account/server replacement, 401/logout, background relaunch and explicit cancellation with the coordinator.
   - Replace `AssistantStore.sendImage`'s ephemeral POST with coordinator submission. Preserve per-conversation request ID semantics; route background responses back to the originating owner/thread, and reconcile persisted history on reopen without automatic duplicate inference.
   - Keep the current composer fallback/status/retry path when ActivityKit is unavailable or dismissed.
   - Add XCTest for send/retry, background completion, reopen/reconcile, owner replacement, logout/cancel cleanup, uncertain outcome and no ledger mutation before confirmation.

5. **Project/docs/contract sync**
   - Update `generate_project.py` output using `python clients/ios/scripts/generate_project.py` after new Swift files; commit the generated project.
   - Update `clients/ios/README.md` feature inventory and platform limits; update `.trellis/spec/frontend/ios-client.md` with background transfer and Live Activity contracts.
   - Keep Android, HarmonyOS, Web and server source untouched.

6. **Verification and delivery**
   - Run `python clients/ios/scripts/generate_project.py`, Trellis task validation, source/manifest checks and `git diff --check` on Windows.
   - Run targeted XCTest locally only if a native toolchain exists; otherwise do not claim it ran.
   - Push the iOS source commit to GitHub and wait for the existing iOS macOS workflow. Confirm XCTest, arm64 device build and unsigned IPA packaging for the exact source commit.
   - Download the matching workflow artifact and verify build metadata, CI checksum, local SHA-256 and IPA structure; publish the IPA path.
   - Record that real background/lock-screen transfer, force-quit behavior, user-disabled Live Activities and Dynamic Island appearance require a physical iPhone and remain unverified unless directly tested.

## High-risk checks / rollback

- Background `URLSession` requires file-backed request content; accidentally setting only `httpBody` would send an empty request. Assert the received bytes equal the existing JSON schema.
- The platform background session persists its URLRequest outside app memory. Keep its only credential in the initially same-origin Cookie header, require a direct non-redirecting endpoint/proxy, restrict delivered TLS challenges to staged HTTPS host/port and reject foreign final responses; never log headers, cancel tasks on logout/owner replacement and avoid persisting another cookie copy.
- The server waits for AI recognition in the same POST and has no durable background job/push path. The Activity can remain at “识别中” while the app is suspended; do not claim remote progress or force-quit completion.
- Live Activities are optional, user/system-controlled, device-specific and time-limited. Feature must continue when no Activity is available.
- Revert only the iOS source, Info.plist, generated project, tests, iOS spec/README and task artifacts. No server migration or deployment rollback is required.