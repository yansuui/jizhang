import { randomUUID } from 'node:crypto';
import { renameSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import { buildApp } from '../src/app.js';
import { AuthService } from '../src/services/auth-service.js';
import { useFamilySpace, write } from './helpers/family-space.js';

const base = '/api/v1/spaces';
const csrf = { 'x-requested-with': 'fetch' };
const bill = {
  type: 0,
  amountCents: 1234,
  accountId: 'builtin-default-account',
  categoryId: 'builtin-expense-food',
  note: '共用',
};

describe('authenticated space routing', () => {
  const f = useFamilySpace();
  it('offers spaces only with central identity and applies session and CSRF guards to every route', async () => {
    const id = randomUUID();
    const routes = [
      ['GET', ''],
      ['POST', ''],
      ['GET', '/members'],
      ['POST', '/invitations'],
      ['POST', '/invitations/' + id + '/actions'],
      ['POST', '/members/' + id + '/actions'],
      ['POST', '/actions'],
      ['GET', '/accounts'],
      ['GET', '/categories'],
      ['GET', '/transactions'],
      ['POST', '/transactions'],
      ['PATCH', '/transactions/' + id],
      ['DELETE', '/transactions/' + id],
      ['GET', '/operations/' + id],
      ['GET', '/audit'],
      ['POST', '/exports'],
    ] as const;
    for (const [method, path] of routes) {
      const url = path ? base + '/' + id + path : base;
      const anon = await f.app.inject({ method, url, headers: csrf });
      expect(anon.statusCode, method + ' ' + url).toBe(401);
      expect(anon.headers['cache-control']).toBe('no-store');
      if (method !== 'GET') {
        const rejected = await f.app.inject({ method, url, headers: { cookie: f.owner.cookie } });
        expect(rejected.statusCode, method + ' ' + url).toBe(403);
        expect(rejected.json().error.code).toBe('CSRF_REQUIRED');
      }
    }
    const auth = new AuthService(f.db, { sessionTtlDays: 1 });
    const uid = await auth.setPassword('owner', 'fixture-password');
    const session = auth.createSession(uid);
    if (!session.ok) throw new Error('Missing fixture session');
    const old = buildApp({ config: f.config, db: f.db, authService: auth });
    try {
      expect(
        (await old.inject({ url: base, headers: { cookie: 'jizhang_session=' + session.token } }))
          .statusCode,
      ).toBe(404);
    } finally {
      await old.close();
    }
  });
  it('does not lease a private ledger for discovery, creation, or scoped access even when the personal file is unavailable', async () => {
    const file = f.identity.getLedger(f.member.userId)!.dbFile;
    renameSync(file, join(f.root, 'offline.db'));
    const lookup = vi.spyOn(f.identity, 'getLedger');
    expect((await f.request(f.member, 'GET', base)).json()).toMatchObject({
      userId: f.member.userId,
      spaces: [],
      invitations: [],
    });
    const s = await f.create(f.member);
    const url = base + '/' + s.spaceId;
    expect(
      (await f.request(f.member, 'GET', url + '/accounts?grantId=' + s.grantId)).statusCode,
    ).toBe(200);
    expect(
      (
        await f.request(
          f.member,
          'POST',
          url + '/transactions',
          write(f.member, s, { ...bill, date: f.now }),
        )
      ).statusCode,
    ).toBe(201);
    for (const personal of [
      'ai/settings',
      'attachments',
      'export',
      'backup',
      'salaries',
      'transfers',
    ]) {
      expect(
        (await f.request(f.member, 'GET', url + '/' + personal + '?grantId=' + s.grantId))
          .statusCode,
      ).toBe(404);
    }
    expect(lookup).not.toHaveBeenCalled();
    expect((await f.request(f.member, 'GET', '/api/v1/accounts')).statusCode).toBe(500);
    expect(
      (await f.request(f.owner, 'GET', url + '/accounts?grantId=' + s.grantId)).statusCode,
    ).toBe(404);
  });
  it('creates once, rejects mutated scopes and keeps stale candidate hints from exposing names', async () => {
    const body = { expectedUserId: f.owner.userId, operationId: randomUUID(), name: '共同开支' };
    for (const changed of [
      { name: '' },
      { name: '  ' },
      { name: 'a'.repeat(65) },
      { name: 'a\nb' },
      { name: 'bad\ud800' },
      { name: 'a\u0000b' },
      { spaceId: randomUUID() },
      { operationId: 'old' },
      { path: 'fake' },
    ]) {
      expect((await f.request(f.owner, 'POST', base, { ...body, ...changed })).statusCode).toBe(
        400,
      );
    }
    expect((await f.request(f.member, 'POST', base, body)).statusCode).toBe(409);
    const created = await f.request(f.owner, 'POST', base, body);
    expect(created.statusCode, created.body).toBe(201);
    const s = created.json();
    expect(s).toMatchObject({ role: 'owner', name: body.name, userId: f.owner.userId });
    expect(
      (
        await f.request(f.owner, 'POST', base, {
          ...body,
          operationId: body.operationId.toUpperCase(),
        })
      ).json(),
    ).toEqual(s);
    expect((await f.request(f.owner, 'POST', base, { ...body, name: 'B' })).statusCode).toBe(409);
    expect(f.identity.db.prepare('SELECT COUNT(*) FROM space_directory').pluck().get()).toBe(1);
    f.identity.db
      .prepare('INSERT INTO space_candidates VALUES (?,?)')
      .run(f.member.userId, s.spaceId);
    const listed = await f.request(f.member, 'GET', base);
    expect(listed.statusCode).toBe(200);
    expect(listed.json()).toMatchObject({ spaces: [], invitations: [] });
    expect(listed.body).not.toContain(s.name);
    const url = base + '/' + s.spaceId + '/accounts';
    expect((await f.request(f.owner, 'GET', url)).statusCode).toBe(400);
    expect(
      (await f.request(f.owner, 'GET', url + '?grantId=' + s.grantId + '&grantId=' + s.grantId))
        .statusCode,
    ).toBe(400);
    expect(
      (await f.request(f.owner, 'GET', url + '?grantId=' + randomUUID())).json().error.code,
    ).toBe('SPACE_GRANT_CHANGED');
    expect(
      (await f.request(f.owner, 'GET', url + '?grantId=' + s.grantId + '&userId=' + f.other.userId))
        .statusCode,
    ).toBe(400);
    expect((await f.request(f.owner, 'GET', base + '?spaceId=' + s.spaceId)).statusCode).toBe(400);
  });
  it('stops serving a cached connection after the schema changes or the ledger freezes', async () => {
    const space = await f.create(f.owner, '家庭 🍜');
    const url = base + '/' + space.spaceId + '/accounts?grantId=' + space.grantId;
    const read = () => f.request(f.owner, 'GET', url);
    expect((await read()).statusCode).toBe(200);
    const db = f.identity.spaces.openActiveLedger(space.spaceId);
    try {
      db.exec('ALTER TABLE space_exports RENAME TO unavailable_exports');
      expect((await read()).statusCode).toBe(503);
      db.exec('ALTER TABLE unavailable_exports RENAME TO space_exports');
      db.transaction(() => {
        db.exec("DELETE FROM space_members; UPDATE space_meta SET state='frozen'");
      }).immediate();
      expect((await read()).statusCode).toBe(404);
      expect((await f.request(f.owner, 'GET', base)).json().spaces).toEqual([]);
    } finally {
      db.close();
    }
  });
});
