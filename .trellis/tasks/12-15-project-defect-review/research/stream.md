# Research: Assistant Responses streaming

- Query: Which current provider-stream paths lose an otherwise recoverable assistant reply?
- Scope: Internal source, tests and in-memory provider events. SSE delimiter rules also reference the external HTML standard.
- Date: 2026-12-15

## Findings

### P2 · A single JSON object followed by explanatory text fails during explicit final-answer streaming

The ordinary generation and workspace routes select streaming for POST Responses with the default `output_text` path (packages/server/src/routes/assistant.ts:333–336, packages/server/src/routes/assistant-workspace.ts:21–23, packages/server/src/services/ai-provider-service.ts:417–421). The same-request recovery contract permits a single balanced object surrounded by prose. The same object with only a prose suffix should preserve its message and pass ordinary turn validation.

I passed the following text through AiProviderStream using an assistant item with phase=final_answer, matching text snapshots and a successful response.completed. The last line is outside the object.

    {"message":"OK","toolCall":null,"clarification":null}
    End

| Variation | Observed result |
| --- | --- |
| Bare JSON | OK |
| Intro line and the same JSON plus End | OK |
| JSON then End in one native text delta | ASSISTANT_STREAM_BOUNDS |
| JSON and End in separate native text deltas | ASSISTANT_STREAM_BOUNDS |
| Same JSON then End, phase null | OK |
| Same JSON then End, completed snapshot only | OK |
| Two adjacent objects | Rejected as expected |

At packages/server/src/services/ai-responses-stream.ts:331–343, a leading opening brace commits the adapter to pushing all remaining text into the strict tokenizer. The tokenizer rejects the first non-whitespace suffix at packages/server/src/services/assistant-stream-tokenizer.ts:242. This bypasses the recovery branch at ai-responses-stream.ts:371–375. The runner propagates the error at assistant-generation-runner.ts:795–798,509–512 before it can recover the object at lines 809–828. The consequence is a failed assistant turn even though the same content succeeds with a leading explanation or a completed-only snapshot. A regression should cover both delta splits and retain rejection of a second object or fence.

### P3 · Bracket-led prose gets mistaken for an array

At packages/server/src/services/ai-responses-stream.ts:83–89 all replies beginning with a left square bracket fail even after JSON parsing has failed. This preempts the existing prose check at packages/server/src/services/assistant-envelope-recovery.ts:167–178,213–215. The streaming contract allows brace-free non-JSON prose as an ordinary answer without a tool or clarification.

The dummy reply [Summary] The monthly report is ready. failed with ASSISTANT_STREAM_BOUNDS in explicit final, phase-null and completed-only modes. The same sentence without the heading worked. A Markdown link at the start also failed, while the same link after a word worked. A real JSON array [1,2] was rejected correctly. This affects fallback prose from compatible providers. Tests should distinguish headings from actual arrays and malformed structured content.

### P3 · CR-only SSE frames are never dispatched

The byte splitter in packages/server/src/services/ai-provider-service.ts:615–620 searches for byte 10. The line reader at lines 643–649 requires LF and strips a preceding CR. A complete valid event using CR delimiters therefore stays in the pending buffer. With an open in-memory source containing only a complete native completion event, LF returned OK immediately and CR errored with AI_PROVIDER_TIMEOUT at the 500 ms test deadline. With the full fixture and a closed stream, LF and CRLF returned OK, while CR reached the pending-buffer rejection at lines 795–798 with AI_RESPONSE_INVALID. An upstream that uses CR can therefore leave the user waiting for a reply that was already supplied. Include CR, LF and split CRLF in a regression. This reader is shared with Chat and its original introduction was not investigated.

## Evidence and references

- .trellis/spec/backend/assistant-streaming.md:17–20,48–54,68–70 defines phase selection, same-response recovery and rejection of malformed JSON values.
- .trellis/spec/backend/ai-provider.md covers native Responses, strict validation, no second inference and terminal handling. .trellis/tasks/12-11-ios-assistant-provider-streaming/design.md:36–41 describes the incremental and buffered paths.
- packages/server/test/ai-responses-stream.test.ts:21–56,72–75 supplies the event structure and drain pattern. Its wrapper test at lines 162–168 always provides a prefix, and its encoder uses LF. packages/server/test/assistant-envelope-recovery.test.ts:47–58,68–86 covers generic prose and array handling.
- The [WHATWG HTML Living Standard, Parsing an event stream](https://html.spec.whatwg.org/multipage/server-sent-events.html#parsing-an-event-stream) defines CRLF, LF and CR as end-of-line sequences. It is a protocol reference. No external provider was contacted.

## Caveats / Not Found

The probes ran from packages/server via node --import tsx --input-type=module on Node v24.14.0 using a local ReadableStream, matching item IDs and positions, and contentPath=output_text. They exercised the production stream reader. Generation status and reachability were traced in source. Actual gateway output frequencies, device behavior and end-to-end persistence were not measured. No product file, ledger, live provider or account was used for these examples beyond reading project source. No evidence of an incorrect ledger write was found in these cases.

## Fix and final verification

- Bracket-led prose regression covers [摘要], English headings, labels with commas, formatted monetary labels, quoted Markdown links, and a sentence containing additional bracketed words. It exercises explicit final deltas, unphased text and completed-only snapshots. Complete arrays, truncated arrays, object-shaped content and scalars remain rejected before publishing prose.
- A route regression streams [摘要] 本月 [支出] with CR-only delimiters. It verifies one successful inference, one exact ordinary text message, zero pending actions and zero ledger transactions. The shared recovery regression checks that the bracket ending does not cause a second rejection during final-turn persistence.
- The shared byte-framing regression covers LF, CR, CRLF, a split CRLF, multiline data, UTF-8 byte splits, an open native completion, invalid post-completion UTF-8, and Chat stop plus DONE finish requirements.
- Final focused coverage passed 5 files and 201 tests. Full workspace tests passed with shared 405/405 and server 1,620/1,620. Workspace lint and typecheck passed. A memory-only matrix passed 1,964 native and Chat streams across mixed delimiters, all uniform line endings, uniform two-way byte splits, and open native completion with an invalid tail.
- No provider endpoint, real ledger or device was contacted. Generic recovery retains conservative treatment of some malformed or ambiguous bracket syntax. The separate JSON object followed by prose finding was not changed in that pass; it is completed in the 2026-12-16 follow-up below.

## Follow-up 2026-12-16: finding 13 (explicit final object followed by prose)

- Root cause: in `json` delivery the adapter handed every `final_answer` character to the strict incremental tokenizer. After the top-level object closed, the tokenizer was in `trailing` and rejected the first non-whitespace character of the suffix (`assistant-stream-tokenizer.ts:241–243`), so the failure fired during the delta or done event before completion could apply `recoveredContent`.
- Fix: `AiResponsesStreamAdapter` now tracks the first balanced top-level object while streaming (`streamJson`): string/escape aware, CR/LF or any chunk split safe. Only the object and trailing JSON whilespace reach the tokenizer, so message text still streams before `response.completed`. The first non-whitespace character after the closing brace starts a held prose tail that is never emitted. At completion, when such a tail exists, the whole selected text must pass the same single-envelope recovery rules as the buffered path (`recoveredContent`: one balanced object, no other braces, no fence tail, no second object) and the recovered object must equal exactly the object that was streamed; no repair can rewrite text already shown. A second object, closing or second fence, brace-bearing tail or malformed object still fails, retaining only the already-emitted object text.
- Unchanged: wrappers with a leading explanation or fence (already buffered and recovered), unphased and completed-only output, pure JSON streaming with trailing whilespace, strict duplicate-key/depth/Unicode checks, Chat streaming, and buffered nondefault/Anthropic/custom paths.
- Regressions: `ai-responses-stream.test.ts` adds 13 cases: one delta, later split deltas, done-only text, message containing `}` and escaped backslash/quote, object streamed before completion with the tail held back (no extra emitted text), and six rejections (adjacent second object, second fenced object, closing fence, fence tail after text, brace tail, second malformed object start). `assistant-stream-routes.test.ts` adds three: explicit final object plus prose saved as one ordinary answer (`outcome=answer`, one inference, zero pending actions, zero transactions); explicit final tool call plus prose recovers as one pending-confirmation card with zero transactions; two adjacent objects leave the generation failed with no pending action or transaction.
- Verification: against the pre-fix adapter the new unit file failed exactly 13 cases (75 passed); with the fix 88 unit tests and 71 route tests pass. Local focused suites, server typecheck/lint/build and shared build are recorded in the release/verification notes. No provider endpoint, real ledger or device was contacted.
