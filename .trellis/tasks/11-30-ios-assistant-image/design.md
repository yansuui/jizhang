# Technical design

## Boundaries

Data flow:

`iOS PhotosPicker/fileImporter → normalized image bytes → authenticated assistant message route → AssistantOrchestrator image branch → AiProviderService native multimodal request → normalized transaction draft → AssistantToolRegistry.prepare(transaction.create) → persisted pending card → existing iOS confirmation → transactional ledger write`.

The action replay fix is independent:

`confirm action → append result message → persist resultMessageId on pending action → repeated confirm reads exact message by id`.

## Result association

Add a nullable `result_message_id` to `assistant_pending_actions` through a new migration. Extend the persistence row/DTO internally with this association and add a setter that is only allowed after a result message has been appended in the same SQLite transaction. The result card also carries an optional `actionId` for client-side observability, but server lookup uses the persisted result-message association as authority. For old confirmed rows without an association, retain a compatibility fallback only when exactly one matching result exists; never silently choose the latest same-tool result when multiple candidates exist.

## Image contract

Add an image attachment discriminator/media type to the server-side attachment metadata while preserving existing CSV/XLSX contracts. The route accepts one image attachment per message, validates:

- MIME: `image/jpeg`, `image/png`, `image/heic`/`image/heif`;
- decoded bytes non-empty and <= 5 MiB;
- safe file name and matching extension/content type;
- SHA-256 calculated server-side.

The user message stores only bounded metadata. The bytes are passed to the orchestrator and provider in memory, then released after the request. The image path never enters the platform-import parser.

## Provider payloads

Add an optional image payload to `AiPromptContext` that is internal to provider transport and never exposed to custom template variables. Native request shapes:

- Chat Completions: user content array with text plus `{type:"image_url", image_url:{url:"data:<mime>;base64,..."}}`;
- Responses: `input` content array with `input_text` and `input_image`;
- Anthropic: user content array with `text` and `image.source={type:"base64",media_type,data}`.

The existing assistant system prompt is extended with an image-extraction instruction and a strict transaction-draft response schema. Native response extraction remains JSON-only and bounded. Custom mode rejects image input before any provider request with `AI_IMAGE_UNSUPPORTED`.

## Draft and confirmation

The extracted draft is validated against current categories/accounts and converted into the existing `transaction.create` tool arguments. Unknown category/account/date/amount remains null/missing and appears in the pending card as a required correction; it is never invented. A successful image request creates one pending action and one assistant tool-card. No ledger mutation occurs until the existing confirm route runs.

## iOS flow

Reuse the existing `NativePhotoPayload.prepare` normalization behavior for the assistant, with a separate `AssistantImageFile` model and digest. Add a composer photo button plus image file importer. Keep image submission per conversation, request-ID stable across uncertain retries, and scoped by API identity/conversation. Render an image attachment metadata row and reuse the existing action review/confirmation sheet for the extracted draft.

## Compatibility and rollback

- Existing CSV/XLSX attachment requests remain unchanged.
- Existing clients ignore additive result `actionId` and image metadata fields they do not decode.
- Migration is additive and reversible by restoring the previous server commit; no financial schema changes.
- If a provider does not support image payloads, the server returns a fixed error and the iOS draft remains retryable without creating a pending ledger action.
