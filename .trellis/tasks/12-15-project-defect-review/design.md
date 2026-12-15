# Review design

## Boundaries and evidence

Trace a user action through the native request, service validation, SQLite rows and resulting view. Use the maintained Android catalogue, Swift sources, shared accounting functions and current backend specs to separate expected differences from defects. Treat the local assistant provider edits as a separate review target. Compare native source behavior with service responses without implying device verification.

## Review cases

- Compare ordinary gross expenses, refund income, balance changes and four-purpose allocations after changes to their source transactions.
- Export synthetic transactions and reimport the unchanged CSV into an isolated ledger with the same accounts and categories. Compare individual references, tags and balances as well as the overall amount.
- Compare tag counts, hierarchy requests and exact tag filters after edits.
- Inspect assistant response handling with synthetic stream events. Verify that a failure cannot be mistaken for a successful result.

## Triage and compatibility

Prioritize wrong account balances, lost financial allocations and incorrect persisted results. Rank blocked edits, incorrect filtering and metadata loss by their reach and recovery cost. Require concrete steps and observable evidence. Preserve existing IDs and distinguish documented gaps from regressions. Review evidence stays under this Trellis task.

## Selected provider fixes

- R4 uses native Responses recovery and its existing shared prose classifier. Check whole JSON first, guard against extracting a nested object from a broken array, and route ordinary bracket-led prose through the bounded text fallback and tokenizer. Keep the explicit JSON delta path intact. Stream validation and final-turn persistence share the bracket classification to preserve text that ends in another bracketed phrase.
- R5 belongs to the provider SSE reader shared by Chat and Responses. Consume CR immediately and suppress a directly following LF even across reads. Respect byte budgets and stop at validated native completion before decoding any optional tail. EOF alone cannot validate an unfinished event.
- The fixes touch independent layers of one stream. They need no migration, client contract change or new provider call. Either can be reverted by removing just its local changes.
