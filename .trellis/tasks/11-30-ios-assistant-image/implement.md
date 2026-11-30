# Implementation plan

1. Add migration and persistence support for `assistant_pending_actions.result_message_id`; update `AssistantResultCard` normalization and exact replay lookup. Add focused server regression for same-tool action A/B.
2. Extend attachment parsing/types for bounded image inputs while keeping platform-import behavior unchanged. Add fixed `AI_IMAGE_UNSUPPORTED`/invalid-image errors.
3. Extend provider context/request builders for Chat Completions, Responses and Anthropic native image payloads. Add image extraction schema/prompt and draft normalization through the existing transaction-create prepare path.
4. Add assistant route/orchestrator image branch that creates a pending transaction card and never writes before confirmation. Add route, provider and transaction-idempotence tests.
5. Add iOS `AssistantImageFile` normalization, PhotosPicker/file importer composer controls, submission/retry state and image attachment rendering. Regenerate `project.pbxproj` after Swift file changes and add XCTest coverage.
6. Run focused server tests/typecheck/lint for changed files. Run iOS project generation and available source checks; use GitHub macOS workflow for XCTest/device compilation, recording any unavailable verification separately.

## Validation commands

- `pnpm --filter @jizhang/server test -- assistant.test.ts assistant-contracts.test.ts assistant-image.test.ts`
- `pnpm --filter @jizhang/server typecheck`
- `pnpm --filter @jizhang/server lint`
- `python clients/ios/scripts/generate_project.py`
- On macOS CI: `bash clients/ios/scripts/ci-build.sh`

## Risk/rollback points

- Migration and result association: verify existing migrations and old confirmed rows before changing confirmation transaction.
- Provider body shapes: use mocked fetch fixtures and assert no image bytes are persisted.
- iOS SwiftUI sheet/composer changes: preserve existing pending request identity and action review presentation.
- No production deployment or real-provider requests in this task.
