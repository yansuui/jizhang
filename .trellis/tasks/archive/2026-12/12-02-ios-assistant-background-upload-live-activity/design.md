# Design — iOS background assistant image upload and Live Activity

## Boundaries and architecture

- Scope is `clients/ios` plus the iOS contract/task documentation. No server/API changes: reuse `POST /api/v1/assistant/conversations/:id/messages` and its existing `clientRequestId` deduplication behavior.
- Keep the current normalizer (`AssistantImageFile.prepare`) and existing response model/history validator. Do not route photos through the regular ephemeral `APIClient.request` once the user submits; hand the already-normalized JSON payload to an app-owned background upload coordinator.
- Add one stable background URLSession identifier, `com.yansuu1.jizhang.ios.assistant-image-upload.v1`. Its delegate owner is created on app launch and reattached by the existing UIApplication delegate when iOS relaunches the process for transfer events.
- Place Activity attributes/state under `clients/ios/Shared/` so the generator compiles the exact same Codable contract into app and WidgetKit extension. Add an ActivityConfiguration to the existing widget extension bundle; do not create another extension target.
- Add `NSSupportsLiveActivities = true` to the app target's Info.plist. Activity request is best-effort and starts while the composer is foregrounded. `ActivityAuthorizationInfo.areActivitiesEnabled`/`Activity.request` failure falls back to the ordinary in-app notice and does not block upload.

## Request and persistence contract

1. Normalize one JPEG/PNG image using current byte/pixel bounds. Construct the same `{clientRequestId, text, attachment:{kind:"image", fileName, contentType, fileBase64}}` JSON object already accepted by the server.
2. Encode the full JSON request into a uniquely named file under Application Support (not the app bundle, cache, shared App Group or conversation history). Set file protection to `completeUntilFirstUserAuthentication`, exclude it from backup, and use no user-identifying filename.
3. Build a same-origin HTTPS POST URLRequest from the current authenticated API client: same `Cookie`, `X-Requested-With: fetch`, Accept/Cache-Control/Content-Type. Background sessions automatically follow redirects and do not call the redirect delegate; do not claim the ephemeral no-redirect guarantee. Require the existing upload endpoint/proxy to return directly; check response origin/path and restrict TLS challenges to staged origins as defense in depth. Do not persist the cookie in the outbox record or log it. Set a resource timeout large enough for the existing server request deadline (180 s) plus network margin; do not exceed the current endpoint's server contract.
4. Submit with `URLSessionUploadTask(with:fromFile:)`; background upload uses the file as the HTTP body, so `httpBody`/`httpBodyStream` are not relied on. Keep request `clientRequestId` unchanged across OS reattachment or an explicit uncertain retry.
5. Persist only a minimal owner-scoped manifest: opaque local submission ID, session identifier/task identifier, API origin, stable account owner key, conversation ID, client request ID, lifecycle state and body-file URL. Account owner key is API origin + immutable user ID, or a one-way session fingerprint when a legacy user has no ID. Never put image bytes, cookie or prompt into Activity attributes or logs. Manifest/body file use file protection and backup exclusion.
6. Use `taskDescription` with the opaque submission UUID to recover the manifest/task mapping. A relaunch recreates the same background session, enumerates/reconciles tasks and does not submit a second POST automatically.

## State and UI contract

Local state machine:

`preparing → uploading(progress best-effort) → recognizing → readyForReview | failed | cancelled`

- Create Activity before enqueueing the transfer while foregrounded. Activity content is limited to safe localized phase text and optional clamped transfer percentage; no amount, merchant, bill note, image name/content, user/account ID, credential or request ID. Animate only the transition when the phase/content state changes, with a duration no longer than two seconds; do not use an infinite loop or timer to imply ongoing background work.
- `didSendBodyData` updates in-app state and Live Activity when the process receives callbacks and the expected byte count is valid. Apple does not promise periodic wakeups for every progress callback while suspended; the last percent may be stale. The compact/minimal Dynamic Island and Lock Screen must remain meaningful with phase text only.
- When all upload bytes are sent, transition to `recognizing`. The existing server keeps the POST open until AI image-draft processing completes; no durable server job or APNs push state exists in this scope. On successful response, validate the JSON MIME/size/origin and conversation message IDs using existing contracts, then publish a generic `readyForReview` state and reconcile the returned messages into the original assistant thread. On failure, publish a generic safe failure; never show raw provider output.
- The Live Activity is presentation only; tapping it opens `jizhang://assistant` through the existing deep-link parser. The existing pending `transaction.create` card remains the only route to confirm/record a bill.
- End terminal activities with a bounded system dismissal policy. Handle `ActivityState.dismissed`, user-disabled Live Activities, unsupported Dynamic Island hardware and `Activity.request` errors without cancelling a transfer.

## Lifecycle, ownership, and recovery

- `JizhangNotificationDelegate` (or a narrowly extracted app delegate bridge) implements `application(_:handleEventsForBackgroundURLSession:completionHandler:)`, maps the identifier to the singleton coordinator, retains the system completion callback, and calls it exactly once on the main queue after `urlSessionDidFinishEvents(forBackgroundURLSession:)`.
- Delegate events map through the persisted opaque submission ID; all published completion/progress updates re-check account owner, conversation and request ID. A newly authenticated account cannot adopt old-account results.
- Sign-out, 401/session end, server/account replacement and explicit cancellation cancel only this app's matching session tasks, end matching activities, and remove protected body/manifest files where allowed. Do not cancel a newer account's task because a late old callback arrived.
- A completed successful response is persisted minimally until the original conversation store adopts/reconciles its messages, then its response/body files are removed. A transient/ambiguous outcome retains the frozen body and original request identity for the existing explicit retry/reconciliation UX; a definite 4xx or terminal user cancellation can remove the body. Sending a new message/attachment may discard the old failure cache according to existing semantics.
- On OS process termination (not force-quit), iOS may relaunch the app to deliver background URLSession events; reattach and reconcile. If user force-quits, iOS cancels the transfer and does not relaunch the app. On next manual launch, identify orphaned submissions and present them as uncertain; only an explicit user retry/reconcile is allowed. Same request ID is used so the backend's existing request dedupe prevents duplicate model inference if the message was already persisted.
- If Live Activities are disabled/dismissed/expired, upload ownership remains with URLSession and the in-app state; activity UI must never be the durable job source of truth.

## Compatibility and security

- Keep the `/messages` JSON schema and existing server processing unchanged. Existing Android/server code is untouched.
- Preserve initial `APIClient` same-origin/cookie/CSRF boundaries and its ordinary ephemeral no-redirect behavior. Background upload cannot preserve the no-redirect guarantee: Apple follows background redirects without the delegate callback. Enforce final response origin/path/type/size and exact HTTPS TLS challenge host/port; these do not retroactively prevent a redirected send. The endpoint/proxy must return directly; no proxy/server change is made in this task.
- The full image body exists on disk only while needed for background transport or explicit uncertain retry. Delete it on terminal reconciliation or owner invalidation; never include it in the outbox JSON manifest, ActivityKit content, analytics or logs.
- No promise after user force-quit, device reboot before first unlock, unavailable network, server/provider deadline, or Live Activity system/user dismissal. No real-time percentage promise while iOS has suspended the process; server-driven updates would require out-of-scope durable jobs/APNs.

## Rollback

- Roll back by removing the background coordinator/Activity configuration and Info.plist declaration, returning `sendImage` to the existing ephemeral request path; do not alter server data or schema.
- On rollback or logout, cancel the named background session tasks and remove owned files. The feature introduces no database migration and no server deployment dependency.

## Platform references

See [Apple platform contracts research](./research/apple-platform-contracts.md) for official URLs and the verified background/Live Activity boundaries.