# Implementation plan

1. Read current provider/config/view/test contracts and applicable Trellis specs. Record UI preview and implementation boundary.
2. Add focused server protocol regression tests; run to prove unsupported Anthropic and raw Responses extraction fail.
3. Add the native mode/defaults/adapters and mode-aware iOS draft/view changes, preserving existing custom settings.
4. Run the focused protocol, provider model, AI, spending-provider and assistant transport suites; run server typecheck and scoped lint.
5. Review the diff, fix supported findings and update provider/iOS documentation plus affected Android inventory and spec. Record exact evidence and remaining Windows/native/live-provider boundaries.

No commits, pushes, hosted build dispatches, deployment or real-provider calls are authorized by this implementation plan.
