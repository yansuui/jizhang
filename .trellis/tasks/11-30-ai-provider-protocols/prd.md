# AI provider protocols: Anthropic and OpenAI Responses

## Goal
Allow the iOS AI configuration to select Anthropic Messages or OpenAI Responses and use the selected protocol through the existing server-owned provider connection.

## Confirmed facts and scope
- The user requested Anthropic and OpenAI Responses in AI configuration and directed the agent never to request approval. Use the existing form and conservative protocol defaults, continuing implementation without another approval gate.
- iOS already exposes Responses only under advanced settings (`clients/ios/Jizhang/Features/Settings/ProviderSettingsView.swift:134`). Anthropic is absent from server modes (`packages/server/src/services/ai-types.ts:7`).
- All provider HTTP requests are server-owned. The necessary server adapter is included; Android product code, deployment, real credentials and ledger changes are excluded.
- Responses currently extracts only `output_text` (`packages/server/src/services/ai-provider-service.ts:839`), while raw HTTP responses contain typed output items.

## Requirements
- R1: Show Chat Completions, OpenAI Responses, Anthropic Messages and custom protocols in the iOS connection section.
- R2: Apply recognized endpoint/response/auth defaults on protocol changes, preserving custom overrides, URL prefixes/queries, saved secrets and unrelated advanced fields.
- R3: Add native Anthropic request construction, version header, encrypted x-api-key authentication, text extraction and standard model discovery using existing transport limits.
- R4: Extract OpenAI Responses typed text output, ignoring reasoning items and rejecting incomplete/refused/empty results; retain compatible gateway `output_text` and explicit custom response paths.
- R5: Retain user-triggered save/test/model-fetch, mutual exclusion, no automatic inference/retries and existing Chat/custom behavior.

## Acceptance criteria
- [ ] AC1/R1-R2: iOS draft tests cover normalization, mode switching, explicit overrides and payload/secret preservation.
- [ ] AC2/R3: Mocked config/provider tests prove Anthropic persistence, auth/version/body/output/model-list contracts and safe failure behavior.
- [ ] AC3/R4: Raw Responses fixtures with reasoning/multiple text blocks succeed; truncated/refused/malformed outputs fail.
- [ ] AC4/R5: Related existing provider and assistant transport tests pass; server typecheck and scoped lint pass.
- [ ] AC5: Update iOS documentation, provider spec and the affected Android inventory boundary. Report Windows/Xcode and live-provider/device validation limits.

## Out of scope
Android UI changes, streaming implementations for new protocols, public API routes, database migrations, model-name recommendations, deployments, commits/pushes and real provider or user-data requests.
