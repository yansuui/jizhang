/**
 * Regression tests for the December 2026 review findings 11 and 06 (server side).
 *
 * Every ledger is an isolated in-memory SQLite database and the DELETE tag route is
 * exercised through Fastify injection, without binding a network port.
 */
import Database from 'better-sqlite3';
import Fastify from 'fastify';
import { describe, expect, it } from 'vitest';
import { initializeDatabase } from '../src/db/index.js';
import { registerMasterDataRoutes } from '../src/routes/master-data.js';
import { MasterDataService } from '../src/services/master-data-service.js';
import { PortabilityService } from '../src/services/portability-service.js';
import { TagCatalogService } from '../src/services/tag-catalog-service.js';
import { ConflictError, TransactionService } from '../src/services/transaction-service.js';

const now = () => Date.UTC(2026, 11, 10, 4);
const date = Date.UTC(2026, 11, 8, 4);
const base = {
  type: 0,
  amountCents: 10000,
  categoryId: 'builtin-expense-food',
  accountId: 'builtin-default-account',
  date,
};

function fixture() {
  const db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  const options = { now, actorId: 'tester' };
  return {
    db,
    tx: new TransactionService(db, options),
    md: new MasterDataService(db, { now }),
  };
}

describe('review finding 11a: hierarchy rename synchronises linked bills', () => {
  it('keeps the stable id, rewrites live bills, leaves soft-deleted history, and filters by id', () => {
    const { db, tx, md } = fixture();
    try {
      const live = tx.create({ ...base, tags: ['差旅'] });
      const removed = tx.create({ ...base, tags: ['差旅'] });
      tx.softDelete(removed.id);

      const before = md.listTagHierarchy().find((tag) => tag.name === '差旅');
      expect(before).toBeDefined();
      const tagId = before!.id;
      db.prepare(
        'INSERT INTO template_tag_mappings (template_id, template_name, tag_id, tag_name, created_at) VALUES (?, ?, ?, ?, ?)',
      ).run('template-audit', '模板', tagId, '差旅', 100);

      const updated = md.updateTag(tagId, { name: '出差' });
      expect(updated.id).toBe(tagId);
      expect(updated.name).toBe('出差');

      expect(tx.getById(live.id)?.tags).toEqual(['出差']);
      expect(tx.getById(removed.id, true)?.tags).toEqual(['差旅']);

      const items = md.listTagHierarchy();
      expect(items.find((tag) => tag.id === tagId)).toMatchObject({
        id: tagId,
        name: '出差',
        count: 1,
      });
      expect(items.some((tag) => tag.name === '差旅')).toBe(false);
      expect(md.listTags()).toEqual([{ name: '出差', count: 1 }]);

      const found = tx.list({ tagId });
      expect(found.total).toBe(1);
      expect(found.items[0]?.id).toBe(live.id);
      // Template mappings are immutable audited history and must keep the old label.
      expect(
        db.prepare("SELECT tag_name FROM template_tag_mappings WHERE template_id = 'template-audit'").get(),
      ).toMatchObject({ tag_name: '差旅' });
    } finally {
      db.close();
    }
  });

  it('keeps children attached and expands the stable parent id across renamed and child bills', () => {
    const { db, tx, md } = fixture();
    try {
      const root = md.createTag('根');
      const child = md.createTag('子', root.id);
      const parentBill = tx.create({ ...base, tags: ['根'] });
      const childBill = tx.create({ ...base, tags: ['子'] });

      const updated = md.updateTag(root.id, { name: '新根' });
      expect(updated.id).toBe(root.id);
      expect(updated.parentId).toBeNull();

      const items = md.listTagHierarchy();
      expect(items.find((tag) => tag.id === child.id)).toMatchObject({
        id: child.id,
        name: '子',
        parentId: root.id,
      });
      expect(tx.getById(parentBill.id)?.tags).toEqual(['新根']);
      expect(tx.getById(childBill.id)?.tags).toEqual(['子']);
      expect(tx.list({ tagId: root.id }).items.map((item) => item.id).sort()).toEqual(
        [parentBill.id, childBill.id].sort(),
      );
      expect(tx.list({ tagId: child.id }).items.map((item) => item.id)).toEqual([childBill.id]);
    } finally {
      db.close();
    }
  });

  it('rejects a rename onto an active name without changing bills or metadata', () => {
    const { db, tx, md } = fixture();
    try {
      const source = md.createTag('源');
      const target = md.createTag('目标');
      const bill = tx.create({ ...base, tags: ['源', '目标'] });

      expect(() => md.updateTag(source.id, { name: '目标' })).toThrow(ConflictError);
      expect(tx.getById(bill.id)?.tags).toEqual(['源', '目标']);
      expect(md.listTagHierarchy().find((tag) => tag.id === source.id)?.name).toBe('源');
      expect(md.listTagHierarchy().find((tag) => tag.id === target.id)?.name).toBe('目标');
    } finally {
      db.close();
    }
  });

  it('creates a distinct old-name tag when a new bill reuses it after a hierarchy rename', () => {
    const { db, tx, md } = fixture();
    try {
      const first = tx.create({ ...base, tags: ['差旅'] });
      const renamedId = md.listTagHierarchy().find((tag) => tag.name === '差旅')!.id;
      md.updateTag(renamedId, { name: '出差' });

      const second = tx.create({ ...base, tags: ['差旅'] });
      const reused = md.listTagHierarchy().find((tag) => tag.name === '差旅');
      expect(reused).toBeDefined();
      expect(reused!.id).not.toBe(renamedId);
      expect(reused!.count).toBe(1);
      expect(tx.list({ tagId: reused!.id }).items.map((item) => item.id)).toEqual([second.id]);
      expect(tx.list({ tagId: renamedId }).items.map((item) => item.id)).toEqual([first.id]);
    } finally {
      db.close();
    }
  });
});

describe('review finding 11b: reusing an old name after a flat rename', () => {
  it('creates a distinct active tag and attaches new bills to it, not to the renamed id', () => {
    const { db, tx, md } = fixture();
    try {
      const first = tx.create({ ...base, tags: ['原名'] });
      md.renameTag('原名', '新名');
      const renamed = md.listTagHierarchy().find((tag) => tag.name === '新名');
      expect(renamed).toBeDefined();
      const renamedId = renamed!.id;

      const second = tx.create({ ...base, tags: ['原名'] });
      const items = md.listTagHierarchy();
      const reused = items.find((tag) => tag.name === '原名');
      expect(reused).toBeDefined();
      const reusedId = reused!.id;

      expect(reusedId).not.toBe(renamedId);
      expect(reused!.count).toBe(1);
      expect(items.find((tag) => tag.id === renamedId)).toMatchObject({
        id: renamedId,
        name: '新名',
        count: 1,
      });
      expect(tx.getById(first.id)?.tags).toEqual(['新名']);
      expect(tx.getById(second.id)?.tags).toEqual(['原名']);
      expect(tx.list({ tagId: reusedId }).items.map((item) => item.id)).toEqual([second.id]);
      expect(tx.list({ tagId: renamedId }).items.map((item) => item.id)).toEqual([first.id]);
      expect(db.prepare('SELECT name FROM tags WHERE id = ?').get(renamedId)).toMatchObject({
        name: '新名',
      });
    } finally {
      db.close();
    }
  });

  it('reuses the old name through a bill edit after the flat rename', () => {
    const { db, tx, md } = fixture();
    try {
      tx.create({ ...base, tags: ['旧名'] });
      md.renameTag('旧名', '新名');
      const renamedId = md.listTagHierarchy().find((tag) => tag.name === '新名')!.id;
      const edited = tx.create({ ...base, tags: ['其他'] });

      tx.update(edited.id, { tags: ['旧名'] });
      const reused = md.listTagHierarchy().find((tag) => tag.name === '旧名');
      expect(reused).toBeDefined();
      expect(reused!.id).not.toBe(renamedId);
      expect(reused!.count).toBe(1);
      expect(tx.getById(edited.id)?.tags).toEqual(['旧名']);
      expect(tx.list({ tagId: reused!.id }).items.map((item) => item.id)).toEqual([edited.id]);
    } finally {
      db.close();
    }
  });

  it('creates the old-name tag when a CSV import comes after the flat rename', () => {
    const { db, tx, md } = fixture();
    try {
      tx.create({ ...base, tags: ['原名'] });
      md.renameTag('原名', '新名');
      const renamedId = md.listTagHierarchy().find((tag) => tag.name === '新名')!.id;
      const port = new PortabilityService(db, { dataDir: ':memory:', now });
      const header = 'id,date,type,amount,category,account,note,tags,isRefund';
      const imported = port.importTransactionsCsv(
        `${header}\nimport-reuse,2026-09-01,expense,10.00,餐饮,默认账户,导入,原名,false`,
      );
      expect(imported.inserted).toBe(1);

      const reused = md.listTagHierarchy().find((tag) => tag.name === '原名');
      expect(reused).toBeDefined();
      expect(reused!.id).not.toBe(renamedId);
      expect(tx.getById('import-reuse')?.tags).toEqual(['原名']);
      expect(tx.list({ tagId: reused!.id }).items.map((item) => item.id)).toEqual(['import-reuse']);
    } finally {
      db.close();
    }
  });

  it('gives a fresh identity when the derived id is held by a renamed soft-deleted row', () => {
    const { db, tx, md } = fixture();
    try {
      tx.create({ ...base, tags: ['旧'] });
      md.renameTag('旧', '新');
      const renamedId = md.listTagHierarchy().find((tag) => tag.name === '新')!.id;
      const catalog = new TagCatalogService(db, now);
      catalog.softDelete(renamedId);

      const assigned = catalog.ensureTag(db, '旧', Date.UTC(2026, 11, 10, 5));
      expect(assigned).not.toBe(renamedId);
      expect(db.prepare('SELECT name, deleted FROM tags WHERE id = ?').get(assigned)).toMatchObject({
        name: '旧',
        deleted: 0,
      });
      expect(db.prepare('SELECT deleted FROM tags WHERE id = ?').get(renamedId)).toMatchObject({
        deleted: 1,
      });
    } finally {
      db.close();
    }
  });
});

describe('review finding 06 (server): DELETE tag route relies on Fastify decoding once', () => {
  it('deletes a tag containing a literal percent without a second decode', async () => {
    const { db, tx } = fixture();
    const app = Fastify({ logger: false });
    try {
      await app.register(registerMasterDataRoutes, { db, now });
      await app.ready();
      const tagged = tx.create({ ...base, tags: ['折扣50%', '50%20off', 'New York', 'New+York'] });

      const percent = await app.inject({
        method: 'DELETE',
        url: '/api/v1/tags/' + encodeURIComponent('折扣50%'),
      });
      expect(percent.statusCode).toBe(200);
      expect(tx.getById(tagged.id)?.tags).toEqual(['50%20off', 'New York', 'New+York']);

      // A literal "%20" in the name must survive one decoding instead of turning into a space.
      const literalPercentResponse = await app.inject({
        method: 'DELETE',
        url: '/api/v1/tags/' + encodeURIComponent('50%20off'),
      });
      expect(literalPercentResponse.statusCode).toBe(200);
      expect(tx.getById(tagged.id)?.tags).toEqual(['New York', 'New+York']);

      // Canonical percent-encoding of whitespace and plus deletes precisely each name.
      const space = await app.inject({
        method: 'DELETE',
        url: '/api/v1/tags/' + encodeURIComponent('New York'),
      });
      expect(space.statusCode).toBe(200);
      expect(tx.getById(tagged.id)?.tags).toEqual(['New+York']);

      const plus = await app.inject({
        method: 'DELETE',
        url: '/api/v1/tags/' + encodeURIComponent('New+York'),
      });
      expect(plus.statusCode).toBe(200);
      expect(tx.getById(tagged.id)?.tags).toEqual([]);
    } finally {
      await app.close();
      db.close();
    }
  });

  it('documents the Android legacy plus-for-space residual: a raw plus stays a literal plus', async () => {
    const { db, tx } = fixture();
    const app = Fastify({ logger: false });
    try {
      await app.register(registerMasterDataRoutes, { db, now });
      await app.ready();
      const spaceTag = tx.create({ ...base, tags: ['New York'] });
      const plusTag = tx.create({ ...base, tags: ['New+York'] });

      // The Android client under review replaces %20 with '+' before sending. The server
      // cannot distinguish that from a canonical literal-plus name, so it does not guess:
      // this raw path selects the literal New+York tag. Android is intentionally unchanged.
      const response = await app.inject({ method: 'DELETE', url: '/api/v1/tags/New+York' });
      expect(response.statusCode).toBe(200);
      expect(tx.getById(spaceTag.id)?.tags).toEqual(['New York']);
      expect(tx.getById(plusTag.id)?.tags).toEqual([]);
    } finally {
      await app.close();
      db.close();
    }
  });
});
