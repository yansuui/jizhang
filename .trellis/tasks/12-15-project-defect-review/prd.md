# Functional review and two assistant stream fixes

## Goal

Prioritize reproducible defects and fix the two selected assistant failures so valid replies reach users intact and on time.

## Background

The baseline is main at ea9474c plus the existing local changes to assistant streaming, its tests and documentation. The current clients are Android and iPhone. Ledger amounts use integer cents and the server calendar uses Asia/Shanghai.

## Requirements

- R1. Compare ledger operations, refunds, totals and data portability with documented accounting rules, including the distinction between gross ordinary spending and net four-purpose spending.
- R2. Check representative native client flows against API behavior and examine the local assistant streaming changes separately from existing code.
- R3. Preserve the working tree and user data. Distinguish reproduced behavior from source-only findings, documented limitations and untested scenarios.
- R4. P3 finding 15. A leading bracket at ai-responses-stream.ts:83–89 preempts the prose fallback at assistant-envelope-recovery.ts:167–178,213–215. Accept headings and links as ordinary answers.
- R5. P3 finding 16. The SSE reader at ai-provider-service.ts:615–620,643–649,795–798 waits for LF, timing out or rejecting complete CR frames. Support all three SSE line endings. See research/stream.md for both reproductions.

## Acceptance criteria

- Each reported issue includes a reachable trigger, expected and observed outcomes, user impact, priority and source locations (R1, R2).
- The review records verification results, limitations and whether the affected code is part of the pre-existing local changes (R2, R3).
- Use only synthetic provider events and isolated test data. Preserve all work outside these fixes (R3).
- Explicit final, unphased and completed-only answers preserve bracket-led Chinese and English prose and Markdown links without tools or clarification. Reject arrays, other non-object JSON, malformed structured input and truncated envelopes (R4).
- Dispatch CR-terminated native completion while the source stays open. Treat split CRLF as one newline. Retain LF, UTF-8, size limits, deadlines, cancellation, native completion and Chat stop plus [DONE] checks (R5).

## Out of scope

The other 14 groups, including the separate JSON object followed by prose case, public API or client changes, deployment, real-device acceptance and an exhaustive audit of every platform remain separate work.
