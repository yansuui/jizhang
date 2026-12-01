# Responses assistant regression follow-up (2026-12-01)

## Scope
- Continue the user's report that iOS build 41 displays an unrecognizable AI reply when using Responses. The working tree initially matched clean `2d2602a` on `main`.
- Reproduce and fix server-side native Responses text selection and buffered assistant JSON parsing using mocked HTTP and disposable databases only.
- Expected source changes: `ai-provider-service.ts` (select final assistant text by phase), `assistant-envelope-recovery.ts` (whole-object recovery using the existing syntax parser), and `assistant-types.ts` (apply that recovery before buffered turn validation).
- Regression changes: native provider protocol fixtures, assistant contract tests, native Responses generation and legacy-message route fixtures, and existing image-flow tests parameterized for Chat/Responses/Anthropic using a native Responses fixture. Update this record and the provider contract with the verified behavior.
- Do not change iOS/Android UI, public DTOs, accounting rules, credentials, stored provider settings, production services, IPA builds, commits or pushes.

## Evidence before changes
- Native Responses extraction currently concatenates all assistant messages without considering `phase`; commentary plus final JSON therefore becomes a non-JSON string.
- The OpenAI Node SDK `src/resources/responses/responses.ts` on `main` declares `phase?: 'commentary' | 'final_answer' | null` and describes commentary as intermediate and final_answer as final. Source checked via the GitHub contents API on 2026-12-01: https://github.com/openai/openai-node/blob/main/src/resources/responses/responses.ts .
- Responses is intentionally buffered. Its returned string reaches `normalizeAssistantProviderTurn` without JSON-envelope recovery, while the Chat stream already has recovery. Existing generation route tests label a mode Responses but use the Chat response path; they do not cover the native output envelope.
- The installed user's exact model, saved response path and actual failed payload are not present in the supplied context. These reproducible defects must not be represented as a captured production incident or live-provider validation.

## Validation plan
1. Add native phase-selection, wrapped-object and generation-route regressions; run before source changes and record exact failures.
2. Make localized repairs, keeping failed/incomplete/refused/unsupported native output rejected and confirmation required for financial writes.
3. Run focused provider/assistant/image suites, server typecheck and scoped lint; review the final diff.

## Results

### Reproduction and repair
- Before source changes, the new provider fixtures reproduced concatenated commentary/JSON and acceptance of commentary-only/unknown-phase output; five whole-object recovery cases failed at `provider.turn must be an object`.
- The first new generation test initially asserted HTTP 201 incorrectly. Corrected it to the existing async HTTP 202 contract, then reran the native route group before source changes: 2 expected success cases failed because the persisted generation status was `failed`; 3 rejection cases passed. No production code or existing expectation was weakened to make that fixture pass.
- Source repair selects explicit final text (including an empty-final failure instead of falling back), retains unphased/null-phase compatibility, and validates every native block/status even when not selected.
- Buffered assistant recovery accepts only one complete object or a whole JSON fence, reusing the existing value-preserving syntax repair. Semantic, tool-registry, request replay and human-confirmation checks remain in force. Transaction-image draft validation remains strict.

### Validation
- Initial repaired subset: 3 test files, 33 passed / 83 intentionally filtered out.
- After adding legacy message coverage, explicit-final failure guards and three-protocol image routes: affected 3 files, 114 passed.
- Final related test set: **12 files / 304 tests passed**, no skips or failures, 11.54 seconds (2026-12-01 10:10 Asia/Shanghai).

```powershell
pnpm --filter @jizhang/server exec vitest run test/ai-provider-protocols.test.ts test/ai-provider-models.test.ts test/ai.test.ts test/ai-spending-provider-contract.test.ts test/assistant-contracts.test.ts test/assistant-envelope-recovery.test.ts test/assistant-stream.test.ts test/assistant-stream-routes.test.ts test/assistant.test.ts test/assistant-image.test.ts test/assistant-generation-persistence.test.ts test/assistant-turn-policy.test.ts --reporter=dot
pnpm --filter @jizhang/server typecheck
pnpm --filter @jizhang/server exec eslint src/services/ai-provider-service.ts src/services/assistant-envelope-recovery.ts src/services/assistant-types.ts test/ai-provider-protocols.test.ts test/assistant-contracts.test.ts test/assistant-stream-routes.test.ts test/assistant-image.test.ts --max-warnings 0
git diff --check
```

- Server TypeScript test configuration: passed.
- Scoped ESLint for all seven changed TypeScript files: passed, zero warnings.
- Independent read-only review of the seven files: no supported substantive findings; the reviewer did not independently execute tests.
- Image route tests for all three protocols prove metadata-only persistence, no ledger mutation before confirmation, one transaction after confirmation and exact replay without more inference. Image pixels are mocked fixture bytes; this is not evidence of model vision quality.
- At the time this implementation report was written, changes were uncommitted and no push, IPA build, production deployment, provider configuration change or real provider/user-data request had been performed. The subsequent explicitly requested release is documented in [release-20261201.md](./release-20261201.md); no auto-committing archive/journal command was run.
- The user's exact installed configuration and failed response have not been captured. The two repaired defects are proven local failure causes, not a claim that either was uniquely established as the cause of the reported production incident. The later release verified production deployment and health, but did not issue a request to the user's real provider or mutate ledger data.
