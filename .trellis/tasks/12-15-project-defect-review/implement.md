# Review and verification plan

1. Record the Git baseline and existing changes. Read current accounting and native-client contracts before evaluating a finding.
2. Check the existing local baseline from the workspace root with `pnpm --filter @jizhang/shared build`, `pnpm -r run typecheck`, `pnpm -r run lint` and `pnpm -r run test`. Record each result separately.
3. Verify service behavior in fresh SQLite memory databases using the server package's `node --import tsx --input-type=module`. Use test transactions and a fixed clock. Compare the individual source rows, returned DTOs, summaries and client-side actions. Stop any experiment requiring a live ledger or real provider.
4. Review native source paths and assistant streaming independently. Cross-check each finding against the call sites, UI restrictions and existing tests. Merge duplicate symptoms with a shared cause.
5. Publish the priority list with reproduction notes, evidence levels, source anchors and gaps. Re-read planning artifacts, check context files, and compare the final worktree with the baseline.

## Selected implementation after review

6. Preserve the existing local work and use the two reproductions in research/stream.md. Limit implementation to findings 15 and 16. Run steps 7 and 8 in parallel.
7. R4. Add native bracket-led prose and rejection tests in ai-responses-stream.test.ts, reproduce the failure and narrow the recovery guard in ai-responses-stream.ts.
8. R5. Add framing tests in ai-provider-sse.test.ts, including split CRLF, an open CR stream and Chat validation. Fix ai-provider-service.ts without decoding a post-completion tail.
9. Review both changes together against backend specs. Run focused provider tests, shared build and workspace lint, typecheck and tests from step 2. Record results and limits. Compare against the original local files before any staging.

## Completed results

- R4 and R5 are implemented in the adapter, shared envelope recovery and transport layers with targeted unit and route regressions. The shared recovery check ensures final-turn persistence agrees with provisional stream validation. The separate finding 13 remains unchanged.
- Focused coverage passed 5 files and 201 tests. Full workspace lint and typecheck passed. Full workspace tests passed with shared 405/405 and server 1,620/1,620.
- A supplementary synthetic matrix passed 1,964 CR/LF/CRLF Chat and Responses streams, mixed delimiters and byte-wise splits. No live provider, database or device was used.
- Source and test files were compared with their pre-existing workspace contents. Preserve earlier user changes, including the other active Trellis task and existing client inventories.

## Follow-up 2026-12-16 (user asked to complete finding 13)

- R6. Explicit final-answer streams now keep a single JSON object followed by explanatory prose: the adapter feeds the strict tokenizer only the first balanced object (plus trailing JSON whilespace) and holds the prose tail back, never emitting it. At completion the whole text is judged by the same single-envelope recovery rules as the buffered path and the recovered object must equal the streamed object, so no repair can rewrite public text. Second objects, fence tails, brace-bearing tails and malformed objects still fail with only the already-emitted object text retained.
- Added 13 unit regressions in `ai-responses-stream.test.ts` and 3 composed route regressions in `assistant-stream-routes.test.ts`; the new unit regressions failed 13 times against the restored pre-fix adapter, then 88 unit + 71 route tests passed with the fix.
- Specs (`assistant-streaming.md`, `ai-provider.md`), the Android A100 note plus a change-log row, the iOS AI configuration note and the review/stream records were updated. Client source was not changed; no real provider, device or ledger was used.
- Follow-up verification: 8 test files / 307 tests passed (`ai-responses-stream` 88, `assistant-stream-routes` 71, `assistant-stream` 32, `ai-provider-sse` 11, `ai-provider-headers` 35, `assistant-envelope-recovery` 15, `assistant-image` 26, `ai-provider-protocols` 29); shared build, server typecheck, lint and build all passed. The 13 new unit regressions failed against the pre-fix adapter (75 old tests passed there).
