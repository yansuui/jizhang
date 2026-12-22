# Project Instructions

## Project Status Document

Read `PROJECT.md` at the repository root before starting work to understand the current architecture, implemented features, accounting invariants, and build/test commands.

When completing a feature, API change, or significant fix, update `PROJECT.md` (the relevant feature/constraint section and the change log) in the same change so future sessions stay accurate.

## Android function inventory maintenance

`clients/android/README.md` is the maintained catalogue of current Android behaviour. Read the affected sections before changing Android UI, repositories or the API contracts consumed by Android. In the same change, update the affected stable feature IDs, fields/validation, entry points, API coverage, known gaps and change log. Preserve IDs when moving or removing features; mark removed entries instead of recycling their IDs. Advance the audit date only after rechecking the corresponding source. Distinguish source implementation from device verification and backend-only capability. `clients/android/ui-redesign/README.md` is a design plan and must not be used as implementation evidence.
