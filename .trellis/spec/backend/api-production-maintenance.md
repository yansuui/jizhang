# API production maintenance handoff

## 1. Scope / Trigger
Known-server maintenance after the 2026-10-13 API cutover. User-confirmed runtime evidence is in `deploy/API-PRODUCTION-README.md`; this does not establish full Android acceptance.

## 2. Signatures
- `deploy/api-production-tools/manage.sh status|config|logs|up|backup`
- `python3 deploy/api-production-tools/archive.py [--apply]`
- Fixed project `jizhang`, production directory `/opt/jizhang-production`, external volume `jizhang_jizhang-data`.

## 3. Contracts
Wrapper sets the volume each invocation and merges base, migration, runtime and image override files in order, with private `.env`. `up` only recreates API with `--no-deps --no-build --pull never`. Archive defaults to dry-run and only renames fixed candidates; never deletes volumes, databases or images. Inspect all containers, including stopped ones, for mount and Compose references. Preserve worker-referenced legacy directories. Environment values and inspect/config JSON remain private.

## 4. Validation / Error Matrix
- Missing config or symlink: wrapper rejects.
- Docker inspect failure, malformed labels or inventory race: archive rejects.
- Candidate or parent mount/Compose reference: candidate blocked.
- Wrong production image, health, volume or config labels: apply rejects.
- Cross-filesystem move or symlink candidate: reject, never copy-and-delete.

## 5. Cases
Good: API updates on the same external volume while worker stays running.
Base: dry-run leaves worker-referenced `/opt/jizhang` blocked.
Bad: recreate from a historical Compose directory and create an empty volume.

## 6. Tests Required
`python -m unittest discover -s deploy/api-production-tools -p 'test_*.py' -v` checks default no-mutation, fail-closed inspect/inventory, parent mounts, stopped worker references, health/image/volume guards and malformed labels. Run `bash -n deploy/api-production-tools/manage.sh`. Mock tests do not prove actual server health or restore capability.

## 7. Wrong vs Correct
Wrong: delete all directories named jizhang or use `down -v`.
Correct: inspect references, archive only unused fixed candidates, keep data and rollback evidence; verify health, root JSON404 and old ledger. Mirror backups off-server. Roll back compatible images without restoring DB over newer writes.

## Scenario: data-only refund migration 028 release gate (2026-12-11)

### 1. Scope / Trigger
A separately authorized production release can apply migration 028 to the already-open owner ledger (027 -> 028). Development fixtures and CI are not production authorization. Invited ledgers remain lazy; an unopened version-21 ledger must not be opened merely to satisfy release validation.

### 2. Signatures
- Complete offline recovery: `createSystemBackup(dataDir, targetDir)`, `verifySystemBackup(bundleDir)`, `restoreSystemBackup(bundleDir, newTargetDir)` from the [system CLI](../../../packages/server/src/cli-system.ts).
- Offline owner initialization: `acquireStorageLock(dataDir)` -> `openDatabase(config)` -> `initializeDatabase(db, dataDir)` -> close DB -> release the owned lock.
- Only API recreation: the fixed four production configuration files, `up -d --no-deps --no-build --pull never jizhang`; hold the existing maintenance lock throughout.

### 3. Contracts
- Stop the only verified production-volume writer before the coordinated backup. Keep it stopped until the candidate restore drill, off-server archive digest/integrity/binding verification, real offline owner migration and exact production diff have passed. Starting the full production API before the strict diff introduces legitimate user/worker writes and invalidates that comparison.
- Migration 028 has no DDL. All table/index/trigger/view SQL and old migration rows must match; append only `(28, 'refund-auto-allocation', applied_at)`.
- Calculate eligible IDs from the old snapshot: live refund income with no allocation row of any status and no refund split-set/split history. Only these IDs may gain revision-1 active allocation rows plus `refund-auto-backfill` audits. Independently recompute cents and source tokens. Preserve all old allocation/split decisions and audit events.
- Only these eligible refunds may have a canonical single-purpose fact cleared and its revision/event appended. The explicit source latch remains explicit; other sources become legacy-override. Same-null/same-source is a no-op. Never skip the entire allocation or purpose tables during comparison.
- Get frozen availability/ratios through candidate Node `FinancialFundService.getConfig()` against the read-only old snapshot. Catch only `FinancialUnavailableError` as the documented skipped-backfill case; other errors block. Python `ZoneInfo` does not have identical acceptance/canonicalization to Node `Intl` (for example lowercase IANA input), so it must not decide service configuration availability.
- `restore-all` revokes identity sessions only in the private drill; explicitly assert the drill sessions are empty. Other identity rows and all unopened ledger rows must match.
- Preserve the old image and private configuration. A recovery claim requires the actual container image ID equal to the expected old ID, running/healthy state and loopback health; a still-healthy candidate is not recovery evidence. Never restore a DB over newer writes automatically.

### 4. Validation & Error Matrix
| Condition | Required result |
|---|---|
| Exact allowed 028 additions, valid ratios, complete backups | Continue to API image switch |
| Existing invalid current config | No backfill, append 028, report skipped count honestly |
| Extra schema, changed bill/salary/split/old audit or wrong target cent/token | Reject before API switch; keep DBs, restore/start only the compatible old image |
| Missing/incorrect off-server acknowledgement | Do not migrate production or switch image |
| Second private-drill startup changes stored state | Reject release |
| Recovery command fails or old image/health is unverified | Report `RECOVERY_FAILED`, not a successful rollback |

### 5. Good/Base/Bad Cases
- Good: owner 27 -> 28, exact additions verified while offline, invited ledger stays 21, then API healthy on the pinned candidate.
- Base: no eligible refunds, only migration record changes.
- Bad: start the public API and interpret a normal login/transaction as a migration defect; or clear existing split history to force all refunds to allocate.

### 6. Tests Required
Synthetic gate negatives must reject an extra table, a changed old migration/bill/salary/split or audit, non-candidate allocation, wrong cent/token, missing revision audit and unrevoked drill sessions. Cover invalid configuration and Node-normalized time zones, plus a forced lazy-ledger migration negative. The private restored candidate must start twice and keep identical post-first-start schema/table fingerprints. These checks do not prove device or real-provider behavior.

### 7. Wrong vs Correct
Wrong: compare every table for total equality, or whitelist whole changing tables, after accepting public writes.
Correct: compare the exact allowed data-only delta before public startup, retain every unrelated row/audit, then verify the pinned image, unchanged runtime topology and health separately.
