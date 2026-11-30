# Design

## Boundary and data flow
`ProviderSettingsView` selects a mode in `ProviderDraft`; the existing authenticated config API validates and encrypts credentials; `AiProviderService` translates the shared prompt context into one protocol request and normalizes its reply. Reuse existing fetch/body/timeout/cancellation/error guards. No accounting paths change.

## Expected files
- iOS `ProviderModels.swift`: centralized endpoint and response defaults plus standard authentication switching.
- iOS `ProviderSettingsView.swift`: move the existing protocol picker into connection settings and add Anthropic.
- iOS `ProviderSettingsTests.swift`: focused draft regression tests.
- Server `ai-types.ts`, `ai-config-service.ts`, `ai-provider-service.ts`: additive `anthropic` mode, config defaults, encrypted x-api-key auth and native request/response/model metadata handling.
- Server focused provider protocol tests and existing discovery/assistant tests as needed.
- iOS README, Android README and AI-provider spec: document source behavior and compatibility limits.

## Protocols
- Chat remains unchanged.
- Responses uses existing instructions/input request and built-in `output_text` extraction contract. Normalize raw `output[].content[]` text while retaining top-level gateway text when raw output is absent. Incomplete/failed/refused output must fail safely.
- Anthropic uses POST `/v1/messages`, top-level system instructions, user messages, bounded `max_tokens`, `x-api-key` and default `anthropic-version: 2023-06-01`. Built-in text extraction collects text blocks, ignores thinking and rejects truncation/refusal/tool output. Remains buffered, as Responses/custom do.
- Explicit nondefault response paths keep existing extraction semantics.
- Model metadata maps only a recognized mode-matching terminal to `/models`. Anthropic pagination must not silently return a partial list.

## Compatibility and defaults
Existing saved modes, ciphertext and paths remain readable. No schema migration. On mode changes, change only recognized defaults; preserve custom authentication/response paths/headers. The iOS picker has the same native form styling. Android source remains unchanged; inventory explicitly records that its picker does not expose Anthropic.

## Validation and rollback
Use in-memory fixtures and mocked fetch only. Run focused Vitest cases before and after implementation, scoped ESLint and server TypeScript. Add XCTest source; Windows cannot run Xcode. Rollback is limited to this task's changes; never reset unrelated work or user configuration.
