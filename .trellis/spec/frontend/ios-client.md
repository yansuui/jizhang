# Native iPhone client contracts

## 1. Scope / trigger

Applies to `clients/ios`, its Xcode project and `.github/workflows/ios.yml`. The approved continuation includes bill/refund editing, account/date filters, four-purpose allocation editing, conversational workspaces, native multi-file import and daily local reminders. See `clients/ios/README.md` for supported behavior; physical-device acceptance remains separate.

## 2. Signatures

- `APIClient.request<Response: Decodable>(_:method:body:)` is the JSON transport boundary.
- `APIClient.stream(_:)` provides authenticated `URLSession.AsyncBytes` for SSE.
- Each client owns an immutable `identity` and `baseURL`; `invalidate()` cancels that session's work.
- Cookie name is `jizhang_session`; mutations require `X-Requested-With: fetch`.
- `python3 clients/ios/scripts/generate_project.py` generates the checked-in project from source/test files without XcodeGen.
- `bash clients/ios/scripts/ci-build.sh` runs native tests, builds an unsigned device app and packages it.
- `download-ipa.ps1 -RunId <id> -Repository <owner>/jizhang` verifies both artifact checksum and source commit.

## 3. Contracts

Native source uses Swift language mode 5 and iOS 17-compatible APIs. Keep app/test project membership synchronized using the generator after adding or removing Swift files. The scheme is `Jizhang`, app module `Jizhang`, bundle ID `com.yansuu1.jizhang.ios`.

Use a dedicated ephemeral URLSession and server-scoped Keychain credentials; preserve cookie domain/path/Secure/expiry behavior. Reject credentialed redirects. A saved username is not authentication: restore requires a successful `/auth/me`. Server/session change must reject stale callbacks and replace feature ownership. Never log passwords, keys or cookies.

Invitation registration uses the same fresh-session activation as login and never
sends the old account's cookie. Validate the complete auth DTO and accepted session
before persisting credentials. A failed public login/register request must not
expire an existing saved account. New auth fields (`id`, `role`, `capabilities`)
are additive for legacy login, but registration requires immutable `id`; admin UI
requires both role `admin` and capability `manageInvitations`. No local username or
missing capability grants admin access. Plaintext invitation codes exist only in
the creation view and are cleared when leaving; never persist passwords or codes.

Amounts are Int64 cents and timestamps epoch milliseconds. Views render authoritative server totals/windows. The current four-purpose fund surface is cumulative; do not silently revive legacy monthly-reset arithmetic. Read-only views and generated action previews must not call accounting confirmation/mutation endpoints.

Financial editors use the existing server operation ID and revision/token contracts. Freeze the submitted payload after an ambiguous response and reconcile/retry that same identity; reopening a sheet within the session must not silently create a duplicate. Ratio edits change current defaults without rebalancing confirmed historical allocations. Refunds are linked income and do not rewrite gross expense. An income can be flagged as a refund inside the editor and linked to one or more original expenses chosen from a paged, searchable, expense-only list (`GET /transactions?type=0`); the flag prefers the built-in 退款 income category, clearing it drops the links, and the server re-validates that every link exists, is undeleted, is an expense and is not itself a refund. A new draft, a newly flagged refund, or an existing linked refund whose links were cleared with no link is refused locally before any request. Only a legacy/imported refund that was already saved unlinked may keep its empty links while other fields are edited. Local validation failures must never freeze the draft as an unconfirmed write — only a genuinely ambiguous response does. Bill detail is a centred modal overlay (`LedgerBillDetailOverlay` + `LedgerBillDetailCard`) on the bill list and Home, so the tab, query, page offset and scroll position survive; the system-sheet wrapper exists only for entry points that already present a sheet (item detail). Capsule actions (edit / record refund / delete) sit at the bottom of the card; delete requires confirmation and broadcasts `ledgerRevision` on success. Daily totals must come from `GET /transactions/daily-summary` for a whole month (the endpoint caps at 32 days) with the displayed calendar zone; decoding is strict, a search revision must match the list page, and the client never sums loaded rows. Allocation templates are retired: no template entry, model, or review action; tags carry the record-level label and old template names are folded into tags by migration 022.

Centred bill cards use the shared `ledgerBillDetail(api:selection:metadata:)` native full-screen presenter, with a transparent presentation background and a full-screen dimming layer. A child `ZStack` inside a NavigationStack cannot cover or block the outer tab/navigation chrome. Do not fix this with list reconstruction or hidden views that still receive touches. Native hit-testing must route tab, navigation and background-list points to the modal; dismissal retains the original scroll view/offset. The modal content remains scrollable, with nested financial editor ownership in the card. Type/account/date filters are a regular List row, never a pinned header or top safe-area inset; per-day statistics use only authoritative bucket values.

Bill rows on Home and in the list are plain-styled Buttons; a plain Button only hit-tests its drawn subviews, so `LedgerTransactionRow` ends with `.contentShape(Rectangle())` and the empty middle of the row opens the detail too. The bill editor's amount accepts a calculator expression (`12.5+3`, `100-30.25`): it is evaluated on-device into one positive integer cents value before the request, `=` collapses the field to that number, an invalid expression is rejected locally with the field left editable, and the raw text is never sent to the server.

The migration-issue sheet (`PlanHistoryView`) may list only rows the user can act on. Only an open `salary`/`unallocated` issue still carrying a provable `source` becomes 待分配收入; open `salary`/`transaction`/`period` rows are archival because live facts (the salary grant, the bill's 资金用途) already decide the balances, so they collapse into one 已归档 count rather than one "来源状态尚不完整" line each. Any other open kind keeps the fund configuration incomplete and is shown as server-side work. The queue never clears itself for bills: the server resolves salary issues only, so a classified bill leaves its archived row `open`.

The plan page's 部分资金待核对 card is live coverage, not that archive, so each figure must lead to its repair path: 待分配工资 opens the allocation sheet, and 未归类账单 pushes `LedgerUnclassifiedBillsView`. That view selects out of authoritative `/transactions` pages (the server has no purpose filter, so never invent a total from a filtered page): live expenses with a null `fundPurpose`, and live ordinary income with a null `fundPurpose` whose `fundIncomeAllocated` is not true. An allocated income is excluded; when the server omits the flag (nil/false) because a saved allocation expired against a changed source, the income reappears as pending and can be re-confirmed. Refunds never enter this list. Each row is written with one purpose through the guarded `PATCH /transactions/:id` using the revision and token returned by `/financial-planning/bill-purposes/:id`. A 4xx other than 408 is a rejection and keeps the row editable; an ambiguous outcome must freeze the exact body and replay the same operation id, never rebuild it. Copy on this surface must keep the two income paths distinct: only `POST /salaries` splits income by the current ratios, while a recorded income bill reaches a purpose only when the user assigns one, so the classifier may never imply that the plan distributed it automatically.

Salary is not "any income". Only `POST /salaries` creates a 工资 record. Every other income and every refund joins the four purposes through `POST /financial-funds/income-allocations` with `operationId`, `transactionId`, `expectedTransactionToken` (read from `/financial-planning/bill-purposes/:id`) and `expectedFundConfigRevision` (read from `/financial-funds/config`). That call freezes the current ratios against the one transaction: it never writes `salary_records`, it keeps the bill, and the bill's amount/date/account/note are untouched. A refund that is allocated stops crediting its original expense's purpose, so it must never also be credited through a split. The bill reports `fundIncomeAllocated: true` only when an active decision still matches the current source facts; never infer it from a null purpose.

An expense still takes exactly one purpose through the guarded `PATCH /transactions/:id`. Both write paths freeze the exact request body after an ambiguous outcome and replay the same operation id; a 4xx other than 408 is a rejection that leaves the row editable. Entries: 未归类账单 (expense purposes and income ratio splits) and 退款待核对 → `LedgerUnallocatedRefundView`.

The income ratio split lives in `LedgerIncomeAllocationStore` and is reachable from the unclassified list, the refund list and the bill card. It must never be implemented by creating a salary record and deleting the bill: that labelled ordinary income as 工资 and lost the bill's tags/category.

A purpose card opens `LedgerFundDetailView`, which lists the evidence behind the cumulative balance instead of recomputing it: `/salaries` rows with the frozen share read per visible row from `/salaries/:id` (the list omits `fundGrant`), plus live bills whose `fundPurpose` matches selected client-side from authoritative `/transactions` pages. Never sum those rows into a balance — the summary owns `balances`, `totals` and `coverage`.

Assistant confirmation/cancellation is scoped to its original conversation and persisted action ID. A late A response can update A and invalidate ledger data, but cannot replace B's messages. Validate action identity/status before publishing success. Historical suggestions require explicit selected action IDs; note-only recommendations cannot be included in apply. Import confirmation requires matching original SHA-256/size, 1–100 explicitly selected eligible rows and the frozen retry body. Never turn uncertain confirmation into a new action.

Workspace-v1 adds typed resource/date selections, readable result paging, schema-driven
draft revision and action-scoped continuation. Persist/freeze uncertain request bodies and
IDs; compare decoded JSON meaning rather than relying on JSONEncoder key order. Repreview
replaces an old card, and each later modification still needs its own approval. Direct
organization selection/page/prepare never serializes a long composer prompt or calls a
model unnecessarily. Date cards use the ledger's Gregorian/Asia-Shanghai calendar.

Native workspace actions use an enum router, actual invitation permissions and the API
identity. Binary uploads/downloads reuse the API session/no-redirect/CSRF boundary. CSV
and merged-platform imports retain exact original files, current reviews and immutable
confirmation retries. Pending file caches are scoped by API and conversation and cleared
on real owner replacement/logout, not ordinary sheet/full-screen presentation. Exports use
protected temporary files; a late response after dismissal must not create an orphan file.
Photo/status reads need mutation tickets so old GET/404 replies cannot undo save/cancel.

Daily local reminders default to device-local 20:00 recording and 21:00 review. Desired
preferences and actual OS authorization/scheduling are separate. Install the notification
delegate early, reconcile schedules serially, and remove owned pending/delivered requests
on logout/401/server/account change. Payloads contain no private ledger amounts or secrets.
A review tap freezes its delivered occurrence's Shanghai ledger day, persists the owner/
conversation/request outbox before inference, and opens one existing generation path.
Duplicate/uncertain taps reconcile that identity; foreground delivery/settings/startup
never starts inference. Legacy login without immutable user ID cannot silently recover
an identity-bound review. System permission and physical notification delivery remain
signed-device acceptance, not claims inferred from notification mocks.

Use the API client's per-session `ledgerRevision` publisher after actual successful writes. Reading or cancelling a pending draft does not change ledger state. Invalidated clients cannot broadcast updates into new sessions.

Home-screen widgets are a display mirror of server aggregates, never a second accounting path. The app writes one App Group JSON snapshot (`group.com.yansuu1.jizhang.ios`) from `/accounts/balances`, `/stats/monthly-trend?months=1` and `/financial-funds/summary`; the `JizhangWidgets` extension renders it with no network, session or ledger access. The file holds only balances, month income/expense, four-purpose balances with funded/gross-spent and coverage counts — never bill rows, notes, tokens or credentials. Validate schema and every amount on write and on read and fall back to the explicit 尚未同步 state rather than zeroes; keep one account per snapshot (server plus immutable user id, session identity for a legacy login), clear it on logout/401/account switch or a cold start that ended without a usable session, prevent an in-flight read from republishing an ended account, and reload WidgetKit when a snapshot is removed or rewritten. An installation without the App Group container performs no widget reads at all. `Shared/` sources compile into both targets; `jizhang://home|plan` is the only widget deep link. App Group entitlement and extension embedding are build-time requirements, but whether a local signing identity grants the group is installation-time and must not be reported as proven by an unsigned CI build.

Account-to-account transfers are edited against `/transfers`: two distinct enabled accounts, integer cents, an epoch-millisecond date and a note, never a type, category or refund link. That endpoint has no operation ID, so the editor cannot reconcile an ambiguous write by replaying it; an unconfirmed submission freezes the draft (`needsVerification`) and the user verifies the result in the transfer list before submitting again, because a second POST would move the money twice. Deletions require confirmation and broadcast `ledgerRevision`.

Historical-organization analysis is started in the background and polled: one assistant generation must never await the whole batched analysis, because the server caps a generation at `MAX_GENERATION_DEADLINE_MS` (180 s) and the second clarification turn would then fail. Template proposals are neither produced nor selectable.

`AssistantSpendingRunStore` owns progress by immutable API identity and run ID. Poll only
GET status, every three seconds for at most 300 reads; tolerate up to three consecutive
transient failures and stop immediately for 401/403/404. Manual refresh starts a fresh
observation ticket; cancellation/disappearance and replaced tickets reject late results.
Validate run ownership, legal status and `0 <= completed <= eligible <= 500` before display.
Show the actual date range and fixed safe failure cause. Opening ready suggestions is a
read, not confirmation or new inference. Unknown server/provider messages retain the
generic fallback; only explicitly allowlisted fixed server messages may explain a stream
failure. Never expose raw provider response text or automatically retry a model request.

Generation events follow the existing backend protocol, including UTF-16 offsets, monotonically increasing sequence, stable provisional/final message identity and snapshot reconciliation. Leaving a view unsubscribes; Stop explicitly cancels server generation. Network loss does not authorize a new inference POST.

`AssistantTraceStore` reads the diagnostic trace of one generation
(`GET /assistant/conversations/:id/generations/:id/trace`) and `AssistantTraceView` renders it
as a collapsed timeline under the bubble. The trace is metadata only — step ordinal, kind,
tool name, argument summary, status, duration — and must never be presented as model reasoning.
It is collapsed by default and expanded automatically when the reply carries an error, because
that is the moment the user needs to know where the reply stopped. A trace read failure is
swallowed: diagnostics must never displace the conversation, replace a message or trigger a
retry. The view is keyed by API identity plus generation id so switching accounts or
conversations cannot show a foreign trace. Android renders no trace in this iteration, so new
message/trace data must stay additive and ignorable by older clients.

Keep POST ownership separate from the current screen's subscription: a delayed A response after A → B → A must resume the currently visible A. Definite client rejections release the draft for editing; ambiguous transport/server failures retain the original request ID and explicit retry notice across reopening. For an image message whose completed history ends in `AI_RESPONSE_INVALID`, retain the normalized image and user text in a non-blocking retry cache; a fresh `clientRequestId` is minted only when the user explicitly retries because the server replays the prior failure under the old ID. The retry cache must not lock the composer; sending another message or attachment may discard it. Move it to the frozen pending-image slot only while that explicit retry is in flight. Validate edited retry text against the same 2,000 UTF-16 code-unit limit before moving the image out of the retry cache; an invalid draft keeps the image available and makes no request. Do not automatically retry; an unsupported-image response keeps its existing configuration guidance and does not offer this parse retry. Successful list mutations invalidate reads started before their completion.

Provider forms read saved configuration before allowing a save. Blank key preserves stored secret. Hidden/redacted settings must not be overwritten by empty defaults. Discovery uses saved connection metadata; initial disabled-connection bootstrap is an explicit user action. Selection edits a draft. Save, model fetch and test are mutually exclusive; testing is never an automatic side effect.

Provider URL templates retain literal `{{model}}`/`{{input}}` placeholders. Validate a substituted sample; do not persist URLComponents serialization that percent-encodes the backend's template braces.

CI uses GitHub macOS/Xcode to build the device app with signing disabled. Package `Payload/Jizhang.app` in `Jizhang-unsigned.ipa`, include SHA-256 and commit metadata, and sign locally using Sideloadly. Apple ID credentials and signing certificates do not belong in the workflow. Artifacts are downloaded only from an identified successful run, with checksum and commit verification.

## Background bill-image upload and Live Activity

### Scope / signatures

Image messages in an authenticated app session use `AssistantImageUploadCoordinator.upload(_:conversationID:api:)`, `activate(api:user:)`, `cancel(conversationID:api:)` and `deactivate(apiIdentity:)`. `APIClient.imageUploadRequest(conversationID:)` constructs the authenticated request. The app delegate reattaches `com.yansuu1.jizhang.ios.assistant-image-upload.v1` and hands the OS completion to `AssistantImageBackgroundCompletion`; call it once after delegate events are persisted. Ordinary API and spreadsheet paths retain the ephemeral session. The new widget configuration is in the existing extension, not another target.

### Contracts

- Wire body remains `{clientRequestId,text,attachment:{kind,fileName,contentType,fileBase64}}` for the existing messages POST. Normalized JPEG/PNG bytes are at most 2 MiB; the complete encoded file is capped at 3 MiB. `uploadTask(with:fromFile:)` sends the file; the URLRequest has no memory body/stream.
- App-private Application Support files use `completeUntilFirstUserAuthentication`, atomic writes, UUID filenames and backup exclusion. The manifest holds owner hash, credential fingerprint, API origin, conversation/request identity, task ID and lifecycle only. It has no plaintext cookie/prompt/photo. A completed response is bounded at 32 MiB and remains protected until its original assistant store adopts it. Clear body/manifest/response on adoption or cancellation; uncertain outcomes retain exact bytes for an explicit retry.
- Match both immutable account/origin ownership and a one-way credential fingerprint, with the current API UUID for live publication. Legacy users use the credential fingerprint rather than username. Reattach by taskDescription UUID plus persisted task ID and original URL/method; missing tasks become uncertain, never automatic POSTs. Old invalidation cannot end a new API owner. Logout/401/account or credential replacement cancel and clear owned tasks/files/activities.
- Initial requests reuse Cookie/CSRF/HTTPS headers; validate response original origin/path, JSON MIME, maximum length and message conversation/IDs. **Background-session exception:** Apple automatically follows redirects and does not invoke redirect rejection. Exact HTTPS trust-challenge host/port checks are additional defense, not a daemon-wide no-redirect guarantee. The existing endpoint/proxy must respond directly. Never claim that inspecting the final URL prevents an earlier redirected send; ordinary ephemeral no-redirect policy is unchanged.
- `AssistantImageActivityAttributes` carries only a random local submission UUID; ContentState is fixed `phase` plus an uploading-only clamped percent. Start only in foreground with OS permission, look up existing activities by submission UUID, serialize update/end and invalidate old queued operations on owner cleanup. Use 0.8-second finite transitions and `jizhang://assistant`; no bill amount/image/name/note/account/session/request ID, APNs or forever animation. Disabled/dismissed activity UI cannot cancel or own a transfer.

### Validation / error matrix

| Condition | Required behavior |
|---|---|
| Process resumes with matching task | Adopt existing task; zero new model POSTs |
| Task missing / network outcome uncertain | Frozen identity and image; explicit retry only |
| Definite non-408 4xx | Release pending upload; safe allowlisted error; remove body |
| Completed `AI_RESPONSE_INVALID` | Adopt error, retain image in editable memory retry cache; explicit retry gets fresh ID |
| New owner / logout / matching 401 / cancel | Cancel owned system task, clear files/activity; reject late old results |
| Foreign/oversized/non-JSON response | Safe uncertain failure, never adopt content |
| Live Activities disabled or user-dismissed | Transfer unaffected; ordinary in-app status remains |
| Force-quit / app suspended / Always-On | No force-quit completion or continuous percentage/animation promise |

### Good / base / bad cases

Good: a protected file-backed upload completes, its original conversation gets a pending card and ledgerRevision stays unchanged. Base: system scheduling leaves the activity at its last phase; foreground history/retry remains explicit. Bad: relaunch automatically uploads again, an old account's response updates the new one, or a Live Activity is treated as proof of a recorded bill.

### Required tests

`AssistantImageUploadTests` asserts file bytes/identity/protection/backup/cleanup, auth+CSRF headers with no in-memory body, response origin/path/MIME/size, explicit uncertain retry, cold orphan restoration with zero POST, original-thread completed adoption, owner/cancellation/401 isolation and once-only background completion. `AssistantImageActivityTests` asserts state/percent normalization and exact encoded-field privacy. Injected ephemeral URLProtocol tests prove app logic only, not daemon scheduling/redirects. Run real XCTest/app+extension/device builds in GitHub macOS; signed-device background/lock-screen/force-quit/permissions/Dynamic Island acceptance remains separate.

### Wrong vs correct

Wrong: `willPerformHTTPRedirection` rejects every background redirect, or successful unsigned CI proves a signed phone's island. Correct: record the platform redirect exception, require a direct endpoint, preserve checks that actually run, and keep native build evidence separate from phone/system evidence.

## 4. Validation and error matrix

| Condition | Required result |
|---|---|
| Invalid or non-HTTPS server address | Visible validation; no credentialed request |
| 401 from old session | Clear/invalidate only its owner; never expire a newer session |
| Bodyless POST | No empty JSON content type |
| Non-JSON API success or invalid DTO | Safe failure, not fabricated empty/zero data |
| SSE gap, unknown owner, malformed frame | Reconcile same generation; never silently concatenate invalid text |
| Conversation switch during a read | Old response cannot replace current messages |
| Blank key / hidden provider field | Preserve stored value unless explicitly cleared/edited |
| Model discovery failure | Keep the draft and selected model |
| Unavailable financial endpoint | Show unavailable/error state rather than an empty account |
| Widget snapshot: unknown schema, implausible amount or damaged file | Widget shows 尚未同步; the app explains App Group state; never render a fabricated zero |
| Widget read fails or session ends | Keep the last valid snapshot for a failed read; remove it on logout/401/account switch |
| Successful CI, no phone detected | Build passed; installation still pending |
| Wrong artifact hash or commit | Refuse local handoff |

## 5. Good / base / bad cases

Good: successful simulator tests and device compilation produce an unsigned IPA, whose checksum is verified before local signing. Base: phone is disconnected, so deliver the verified IPA and record device installation pending. Bad: rename a simulator app to IPA and call it installed, upload Apple credentials to CI, or equate compilation with device acceptance.

Good: the user reads history while the current stream advances and gets a jump-to-latest affordance. Bad: every text delta forcibly scrolls the view, or a stream retry starts another paid request.

## 6. Required checks

- Core tests: URL/origin checks, CSRF, bodyless POST, cookie persistence/expiry, exact monetary decoding, safe errors and ownership/401 behavior.
- Assistant tests: real wire shapes, framing/Unicode, sequence gaps, terminal replacement, same-draft identity and snapshot freshness.
- Background tests: read-only ready handoff, transient recovery, manual observation restart,
  missing/wrong-owner/invalid-count rejection, leaving-view cancellation and finite safe
  error mapping without provider detail leaks.
- Provider tests: bootstrap, secret/hidden field preservation, model selection/discovery failure and exclusivity.
- Ledger tests: actual read DTOs, exact cents and authoritative window/fund contracts.
- Native build/test/package on macOS; inspect the real simulator launch artifact. Large fonts, keyboard, long chats, provider latency and physical installation remain separate acceptance evidence.

## 7. Conversational and native-workspace ownership

Negotiate `clientCapabilities: ["workspace-v1"]` for the additive typed selection,
revision and continuation protocol. Resource choices preserve server IDs across pages;
revision replaces the previous immutable action, and every write requires its own
visible confirmation. Read-only daily scope is enforced by the server workflow too.
Native destinations use `NativeWorkspaceRoute`, never model URLs. Passwords, keys,
invitation plaintext and file bytes stay in native forms rather than conversation facts.
Shared import counters use neutral labels (insert/skip/ignore counts), because the same
DTO appears in rollback previews and actual results. Before confirmation, identify the
CSV result as an estimate with no write; after confirmation, label the retained preview
as historical. Past-tense success text requires the actual confirmed receipt.

CSV/platform import stores retain their frozen request and file identity per API owner,
conversation and source message. Clear these caches on actual API replacement/logout;
view disappearance also occurs during ordinary modal presentation. Binary download and
photo operations use request tickets so late results cannot recreate dismissed files or
overwrite a later save/cancellation.

Successful source-bound native operations return only typed receipt identifiers.
`NativeWorkspaceCompletionRelay` keeps the latest receipt for that same source until
the root workspace actually dismisses; owner replacement clears it. The Assistant then
posts `workspace/native-completions` using a canonical stable request ID and adopts the
returned generation in the original conversation. Uncertain submission retains that
request, and opening a capability without a conversation source never creates inference.
Server receipt verification establishes current authoritative state, not device sharing
or client causation. Credential/logout/server-switch actions end their auth scope instead.

Daily reminders are local notifications: editable 20:00/21:00 defaults, actual permission
state and active immutable owner scheduling. Only a notification tap authorizes review;
startup/foreground/reconnection do not. Persist the owner/date/request outbox before
submission. `NativePresentationGate` retains FIFO intents until the true presenter is
available and acknowledges only actual destination appearance. Multiple delivery dates
must retain separate tap authority and serialize their conversation/generation handoff.
A manual `记一笔` tap mints a fresh intent every time, so all recording targets share one
queue slot: a repeat tap replaces the pending request instead of stacking a second editor
presentation after dismissal. Review intents keep their own identity and FIFO order, and
the recording slot only suppresses duplicates — it never blocks a later recording in the
same session. The presented sheet value carries its queue request ID (`NativeRecordingSheet`/
`NativeWorkspaceSheet`) and acknowledges that ID on appearance; it must not read a second
binding that the sheet content may have captured before the presentation was requested.
A bounded appearance wait never clears a binding while a modal is on screen, and a busy
presenter is never accepted as an acknowledgement (`NativePresentationRecovery`): the request
stays pending until the destination itself appears, a busy presenter is re-checked once the
presentation settles, and only a binding that never became a presentation is cleared and
re-armed. A request whose bounded wait times
out is re-armed automatically a bounded number of times (falling back to the explicit retry
button) instead of waiting for a manual retry tap.

### Daily-review result navigation

1. **Scope / trigger:** A review reminder tap must open its dated conversation even when
   another Assistant chat is already pushed. The Assistant owns its NavigationStack;
   the app tab must not wrap it in a second stack.
2. **Signatures:** `AssistantReviewNavigation.beginReview(_:)`,
   `resolveReview(_:for:)`, `open(_:)`, `updatePath(_:)`,
   `beginManualNavigation()` and `resolveManualNavigation(_:revision:)` own the
   destination only. `AssistantStore.launchDailyReview(_:checkpoint:)` still owns
   the existing durable read-only generation/reconciliation path.
3. **Contracts:** Attach the review `.task(id: launch?.presentationID)` to the stable
   navigation container, not the disappearing List. Publish a result only for the exact
   pending tap receipt and API identity; replace the path with one conversation, never
   stack duplicates. Manual choices/back navigation/departure invalidate that receipt;
   delayed manual creation/capability callbacks carry their own navigation revision.
   Preparing a review shows its frozen date; inference stays behind the persisted tap.
4. **Validation / error matrix:** Wrong owner or changed receipt -> no navigation;
   old A after B/manual choice -> retain A's store result but keep the current path;
   nil launch result -> clear matching preparation and retain the store's existing error;
   duplicate tap -> reopen original conversation with no new generation POST.
5. **Good / base / bad:** Good: tap B while chat A is pushed and automatically read B.
   Base: an uncertain request opens the existing recovery state with its frozen ID.
   Bad: merely selecting the Assistant tab is treated as result display, or reopening
   silently creates another model request.
6. **Tests required:** `AssistantDailyReviewNavigationTests` covers receipt/manual/back/
   departure ownership and hosts the actual `MainTabView` with synthetic notification/API
   fixtures for A -> B -> repeated A; assert exactly two daily-review POSTs, original
   dates, two conversation creations and zero ledgerRevision changes. The chat's workspace
   GET proves its destination task ran, not real OS notification delivery. Keep existing
   DailyReminder/AssistantWorkspace/NativePresentationGate regressions. Native XCTest and
   signed-device delivery remain unverified until actually executed.
7. **Wrong vs correct:** Wrong: start review in the list's `.task` and set a hidden item
   binding after await. Correct: a stable stack task resolves only its current receipt's
   explicit path; it reuses the existing store instead of duplicating inference.

## 8. Wrong vs correct

- Wrong: defaulting a failed balance response to zero. Correct: typed decoding and visible error/retry.
- Wrong: persisting a new login cookie before validating its response. Correct: validate response shape, then retain the accepted session.
- Wrong: accepting an arbitrary download labelled latest. Correct: successful run ID, expected commit and SHA-256.
- Wrong: a Windows source scan proves iOS compilation. Correct: record actual GitHub Xcode and XCTest outcomes, then separately record local installation.
- Wrong: a widget sums loaded bills, or writes zeros when a read fails. Correct: copy the server aggregates, keep the last valid snapshot on failure, and clear it when the account changes.
