import { setImmediate } from 'node:timers/promises';
import { encodeCsv, encodeCsvWithBom } from '@jizhang/shared';
import type { FastifyReply } from 'fastify';
import {
  audit,
  conflict,
  forbidden,
  invalid,
  nextCursor,
  onlyFields,
  pageOffset,
  SpaceError,
  type SpaceContext,
  type SpaceWrite,
  WRITE_FIELDS,
} from './access.js';
import { ledgerVersion, ORDINARY_FILTER } from './transactions.js';

const AUDIT_PAGE = 50;
const BATCH = 128;
const COLUMNS = ['id', 'date', 'type', 'amountCents', 'accountName', 'categoryName'] as const;

type Authorized = <T>(work: (ctx: SpaceContext) => T) => T;
interface Receipt {
  fromDay: string;
  toDay: string;
  rowCount: number;
  delivery: 'started' | 'finished' | 'interrupted';
}
interface AuditRow {
  seq: number;
  createdAt: number;
  actorId: string | null;
  grantId: string | null;
  event: string;
  resourceId: string;
  role: string | null;
  operationId: string | null;
}
const EXPORT_FIELDS =
  'e.from_day AS fromDay, e.to_day AS toDay, e.row_count AS rowCount, e.delivery';

export function auditPage(ctx: SpaceContext, query: Record<string, unknown>) {
  if (ctx.role !== 'owner') forbidden();
  onlyFields(query, ['grantId', 'cursor']);
  // A terminal delivery update changes the view without appending an event. For
  // any fixed last seq the outstanding count can only decrease.
  const version = JSON.stringify([
    'audit',
    ctx.db
      .prepare(
        `SELECT MAX(seq),
    (SELECT COUNT(*) FROM space_exports WHERE delivery = 'started') FROM space_audit`,
      )
      .raw()
      .get(),
  ]);
  const offset = pageOffset(ctx, query, version);
  const rows = ctx.db
    .prepare(
      `SELECT a.seq, a.created_at AS createdAt, a.actor_id AS actorId,
      a.grant_id AS grantId, a.event, a.resource_id AS resourceId, a.role, a.operation_id AS operationId,
      ${EXPORT_FIELDS}
    FROM space_audit a LEFT JOIN space_exports e USING(operation_id)
    ORDER BY a.seq DESC LIMIT ? OFFSET ?`,
    )
    .all(AUDIT_PAGE + 1, offset) as (AuditRow & (Receipt | Record<keyof Receipt, null>))[];
  return {
    items: rows
      .slice(0, AUDIT_PAGE)
      .map(({ fromDay, toDay, rowCount, delivery, ...event }) =>
        delivery ? { ...event, fromDay, toDay, rowCount, delivery } : event,
      ),
    nextCursor: rows.length > AUDIT_PAGE ? nextCursor(ctx, offset + AUDIT_PAGE, version) : null,
  };
}

function midnight(day: unknown): number {
  if (typeof day !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(day)) invalid();
  const date = new Date(day + 'T00:00:00Z');
  if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== day) invalid();
  return date.getTime() - 8 * 3600000;
}

// Left joins keep a damaged reference visible to the preflight count. Never
// silently drop a bill or include a private field while assembling the rows.
const RANGE = `FROM transactions t
  LEFT JOIN accounts a ON a.id = t.account_id
  LEFT JOIN categories c ON c.id = t.category_id
  WHERE ${ORDINARY_FILTER} AND t.date >= ? AND t.date < ?`;

function register(ctx: SpaceContext, body: SpaceWrite) {
  if (ctx.role !== 'owner') forbidden();
  onlyFields(body, [...WRITE_FIELDS, 'fromDay', 'toDay', 'columns']);
  const { fromDay, toDay, columns, operationId } = body;
  const from = midnight(fromDay);
  const to = midnight(toDay);
  if (
    from >= to ||
    !Array.isArray(columns) ||
    columns.length !== COLUMNS.length ||
    COLUMNS.some((column, i) => column !== columns[i])
  )
    invalid();
  const { db, userId, grantId, spaceId } = ctx;
  const prior = db
    .prepare(
      `SELECT a.actor_id, a.grant_id, a.event, ${EXPORT_FIELDS}
    FROM space_audit a LEFT JOIN space_exports e USING(operation_id) WHERE a.operation_id = ?`,
    )
    .get(operationId) as
    (Receipt & { actor_id: string; grant_id: string; event: string }) | undefined;
  const scope = { userId, spaceId, grantId, operationId, fromDay, toDay };
  if (prior) {
    if (
      prior.actor_id !== userId ||
      prior.grant_id !== grantId ||
      prior.event !== 'export' ||
      prior.fromDay !== fromDay ||
      prior.toDay !== toDay
    )
      throw new SpaceError(
        409,
        'SPACE_OPERATION_MISMATCH',
        'The operation identifier has already been used.',
      );
    return { replay: { ...scope, delivery: prior.delivery, rowCount: prior.rowCount } };
  }
  const { rowCount, broken } = db
    .prepare(
      `SELECT COUNT(*) AS rowCount,
    MAX(typeof(t.id) <> 'text' OR t.id = '' OR typeof(t.date) <> 'integer' OR
      typeof(t.amount_cents) <> 'integer' OR t.amount_cents NOT BETWEEN 1 AND ? OR
      typeof(a.name) <> 'text' OR typeof(c.name) <> 'text') AS broken ${RANGE}`,
    )
    .get(Number.MAX_SAFE_INTEGER, from, to) as { rowCount: number; broken: number | null };
  if (broken || !Number.isSafeInteger(rowCount)) throw new Error('Invalid shared export records.');
  audit(ctx, 'export', operationId, operationId, grantId);
  db.prepare(
    `INSERT INTO space_exports(operation_id,from_day,to_day,row_count,delivery)
    VALUES(?,?,?,?,'started')`,
  ).run(operationId, fromDay, toDay, rowCount);
  return { db, scope, from, to, rowCount, version: ledgerVersion(ctx) };
}

// The shared encoder quotes delimiters and doubles embedded quotes. Also
// neutralize operators hidden behind controls, BOMs or leading whitespace.
function cell(value: string) {
  return /^[\s\p{Cc}\p{Cf}]*[=+@\-＝＋－＠]/u.test(value) ? "'" + value : value;
}

interface RecordRow {
  id: string;
  date: number;
  type: number;
  amountCents: number;
  accountName: string;
  categoryName: string;
}
function batch(ctx: SpaceContext, from: number, to: number, after: string) {
  const rows = ctx.db
    .prepare(
      `SELECT t.id, t.date, t.type, t.amount_cents AS amountCents,
      a.name AS accountName, c.name AS categoryName ${RANGE}
    AND (t.date,t.id) > (?,?) ORDER BY t.date, t.id LIMIT ?`,
    )
    .all(from, to, from, after, BATCH) as RecordRow[];
  const body = encodeCsv(
    rows.map((row) => [
      cell(row.id),
      String(row.date),
      String(row.type),
      String(row.amountCents),
      cell(row.accountName),
      cell(row.categoryName),
    ]),
  );
  return { body, last: rows.at(-1), count: rows.length };
}

function drain(raw: FastifyReply['raw']): Promise<boolean> {
  return new Promise((resolve) => {
    const clear = () => {
      clearTimeout(timer);
      raw.off('drain', ready);
      raw.off('close', stop);
      raw.off('error', stop);
    };
    const ready = () => {
      clear();
      resolve(true);
    };
    const stop = () => {
      clear();
      resolve(false);
    };
    const timer = setTimeout(stop, 15000);
    raw.once('drain', ready);
    raw.once('close', stop);
    raw.once('error', stop);
  });
}

export async function exportCsv(
  reply: FastifyReply,
  body: SpaceWrite,
  authorized: Authorized,
): Promise<void> {
  const job = authorized((ctx) => register(ctx, body));
  if (job.replay) {
    reply.send(job.replay);
    return;
  }
  const { raw } = reply;
  const { scope, db } = job;
  const withCurrentVersion: Authorized = (work) =>
    authorized((ctx) => {
      if (ctx.role !== 'owner') forbidden();
      if (ledgerVersion(ctx) !== job.version) conflict();
      return work(ctx);
    });
  let settled = false;
  const settle = (delivery: 'finished' | 'interrupted') => {
    if (settled) return;
    settled = true;
    // Finalize only our own reservation, even after revocation. This never
    // reads new ledger data and runs before the route releases its lease.
    try {
      db.prepare(
        "UPDATE space_exports SET delivery=? WHERE operation_id=? AND delivery='started'",
      ).run(delivery, scope.operationId);
    } catch {
      // 'started' deliberately remains an unknown outcome, never a replay permit.
      reply.log.error('Unable to finalize shared export delivery.');
    }
  };
  raw.prependOnceListener('finish', () => settle('finished'));
  raw.prependOnceListener('close', () => settle('interrupted'));
  let sent = 0;
  let date = job.from;
  let after = '';
  let started = false;
  try {
    do {
      // Never hold an SQLite writer lock while waiting for the event loop or
      // a slow client. Recheck before the first byte and every later chunk.
      await setImmediate();
      if (raw.destroyed || settled) {
        settle('interrupted');
        return;
      }
      const page = withCurrentVersion((ctx) => batch(ctx, date, job.to, after));
      if (page.count !== Math.min(BATCH, job.rowCount - sent)) conflict();
      const chunk = started
        ? '\n' + page.body
        : encodeCsvWithBom([COLUMNS]) + (page.count ? '\n' + page.body : '');
      // The identity database is independent. A session can expire or be
      // revoked during the query or encoding, even with a space write lock.
      const writable = withCurrentVersion(() => {
        if (!started) {
          reply.hijack();
          started = true;
          for (const [name, value] of Object.entries(reply.getHeaders())) {
            if (value !== undefined) raw.setHeader(name, value);
          }
          raw.writeHead(200, {
            'content-type': 'text/csv; charset=utf-8',
            'content-disposition': 'attachment; filename="jizhang-shared-transactions.csv"',
            'cache-control': 'no-store',
            'x-space-id': scope.spaceId,
            'x-grant-id': scope.grantId,
            'x-user-id': scope.userId,
            'x-operation-id': scope.operationId,
          });
        }
        return raw.write(chunk);
      });
      if (page.last) {
        date = page.last.date;
        after = page.last.id;
      }
      sent += page.count;
      if (!writable && !(await drain(raw))) {
        raw.destroy();
        return;
      }
    } while (sent < job.rowCount);
    raw.end();
  } catch (error) {
    settle('interrupted');
    if (!started) throw error;
    // Do not terminate a partial file with a successful final HTTP chunk.
    raw.destroy();
  }
}
