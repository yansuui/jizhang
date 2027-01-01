import { randomUUID } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { openIdentityStore } from '../src/identity/store.js';
import {
  useFamilySpace,
  write,
  type FamilyGrant as Grant,
  type FamilyUser as User,
} from './helpers/family-space.js';

const f = useFamilySpace();
const spaces = '/api/v1/spaces';

async function list(user: User) {
  const result = await f.request(user, 'GET', spaces);
  expect(result.statusCode, result.body).toBe(200);
  return result.json();
}

function roster(space: Grant, user = f.owner) {
  return f.request(user, 'GET', spaces + '/' + space.spaceId + '/members?grantId=' + space.grantId);
}

async function offer(space: Grant, user = f.member) {
  const res = await f.request(
    f.owner,
    'POST',
    spaces + '/' + space.spaceId + '/invitations',
    write(f.owner, space, { recipientId: user.userId }),
  );
  expect(res.statusCode, res.body).toBe(201);
  return res.json<{ invitationId: string; role: string; expiresAt: number }>();
}

function respond(
  space: Grant,
  invitationId: string,
  action = 'accept',
  user = f.member,
  extra: Record<string, unknown> = {},
) {
  return f.request(
    user,
    'POST',
    spaces + '/' + space.spaceId + '/invitations/' + invitationId + '/actions',
    {
      operationId: randomUUID(),
      expectedUserId: user.userId,
      spaceId: space.spaceId,
      invitationId,
      action,
      ...extra,
    },
  );
}

function change(space: Grant, target: Grant, action: string, extra: Record<string, unknown> = {}) {
  const memberId = f.member.userId;
  return f.request(
    f.owner,
    'POST',
    spaces + '/' + space.spaceId + '/members/' + memberId + '/actions',
    write(f.owner, space, { action, memberId, targetGrantId: target.grantId, ...extra }),
  );
}

function act(user: User, space: Grant, action: string, extra: Record<string, unknown> = {}) {
  return f.request(
    user,
    'POST',
    spaces + '/' + space.spaceId + '/actions',
    write(user, space, { action, ...extra }),
  );
}

describe('targeted invitations', () => {
  it('shows an offer only to its recipient and grants only the offered role, once', async () => {
    const space = await f.create();
    const { invitationId, role, expiresAt } = await offer(space);
    expect(role).toBe('viewer');
    expect(expiresAt).toBe(f.now + 604_800_000);
    expect((await list(f.member)).invitations).toMatchObject([
      { spaceId: space.spaceId, invitationId, role, expiresAt },
    ]);
    expect((await list(f.other)).invitations).toEqual([]);
    expect((await respond(space, invitationId, 'accept', f.other)).statusCode).toBe(404);
    expect(
      (await respond(space, invitationId, 'accept', f.member, { role: 'editor' })).statusCode,
    ).toBe(400);
    const operationId = randomUUID();
    const accept = () => respond(space, invitationId, 'accept', f.member, { operationId });
    const joined = await accept();
    expect(joined.statusCode, joined.body).toBe(200);
    expect(joined.json()).toMatchObject({
      role: 'viewer',
      userId: f.member.userId,
      spaceId: space.spaceId,
    });
    expect((await accept()).statusCode).toBe(404);
    expect((await respond(space, invitationId)).statusCode).toBe(404);
    const member = joined.json<Grant>();
    expect((await roster(member, f.member)).statusCode).toBe(403);
    const ownerView = await roster(space);
    expect(ownerView.statusCode, ownerView.body).toBe(200);
    expect(ownerView.json().members).toEqual(
      expect.arrayContaining([
        { userId: f.member.userId, grantId: member.grantId, role: 'viewer' },
        { userId: f.owner.userId, grantId: space.grantId, role: 'owner' },
      ]),
    );
    expect(ownerView.json().invitations).toEqual([]);
  });

  it('rejects duplicate, self, malformed and existing-member invitations without extra audits', async () => {
    const space = await f.create();
    const url = spaces + '/' + space.spaceId + '/invitations';
    const body = write(f.owner, space, { recipientId: f.member.userId, role: 'editor' });
    const send = (payload: Record<string, unknown>) => f.request(f.owner, 'POST', url, payload);
    for (const invalid of [
      { role: 'owner' },
      { role: null },
      { recipientId: 1 },
      { nickname: 'x' },
    ]) {
      expect((await send({ ...body, ...invalid })).statusCode).toBe(400);
    }
    expect((await send({ ...body, recipientId: f.owner.userId })).statusCode).toBe(409);
    const first = await send(body);
    expect(first.statusCode, first.body).toBe(201);
    expect((await send(body)).json()).toEqual(first.json());
    expect((await send({ ...body, role: 'viewer' })).statusCode).toBe(409);
    expect((await send({ ...body, operationId: randomUUID() })).statusCode).toBe(409);
    const accepted = await respond(space, first.json().invitationId);
    expect(accepted.json().role).toBe('editor');
    expect((await send({ ...body, operationId: randomUUID() })).statusCode).toBe(409);
    const db = f.identity.spaces.openActiveLedger(space.spaceId);
    try {
      expect(db.prepare('SELECT COUNT(*) FROM space_audit').pluck().get()).toBe(3);
    } finally {
      db.close();
    }
  });

  it('expires at the first invalid millisecond, releases the slot and keeps declines final', async () => {
    const space = await f.create();
    const first = await offer(space);
    f.now = first.expiresAt - 1;
    expect((await list(f.member)).invitations).toHaveLength(1);
    f.now += 1;
    expect((await respond(space, first.invitationId)).statusCode).toBe(404);
    expect((await list(f.member)).invitations).toEqual([]);
    expect((await roster(space)).json().invitations).toEqual([]);
    const next = await offer(space);
    expect((await respond(space, next.invitationId, 'decline')).statusCode).toBe(200);
    expect((await respond(space, next.invitationId)).statusCode).toBe(404);
    const final = await offer(space);
    const db = f.identity.spaces.openActiveLedger(space.spaceId);
    try {
      const state = db.prepare('SELECT state FROM space_invites WHERE id = ?').pluck();
      expect(state.get(first.invitationId)).toBe('expired');
      expect(state.get(next.invitationId)).toBe('declined');
      expect(state.get(final.invitationId)).toBe('pending');
    } finally {
      db.close();
    }
  });

  it.each(['accept', 'revoke'])(
    'honors %s committing first across independent connections',
    async (first) => {
      const space = await f.create();
      const { invitationId } = await offer(space);
      const identity = openIdentityStore({ config: f.config, legacyDb: f.db, now: () => f.now });
      const second = buildApp({
        config: f.config,
        db: f.db,
        identityStore: identity,
        now: () => f.now,
      });
      try {
        await second.ready();
        const before = await second.inject({
          method: 'GET',
          url: spaces,
          headers: { cookie: f.member.cookie },
        });
        expect(before.json().invitations).toMatchObject([{ invitationId }]);
        const url = spaces + '/' + space.spaceId + '/invitations/' + invitationId + '/actions';
        const accept = () =>
          second.inject({
            method: 'POST',
            url,
            headers: { 'x-requested-with': 'fetch', cookie: f.member.cookie },
            payload: {
              operationId: randomUUID(),
              expectedUserId: f.member.userId,
              spaceId: space.spaceId,
              invitationId,
              action: 'accept',
            },
          });
        const revoke = () =>
          f.request(
            f.owner,
            'POST',
            url,
            write(f.owner, space, { invitationId, action: 'revoke' }),
          );
        const winner = first === 'accept' ? await accept() : await revoke();
        const loser = first === 'accept' ? await revoke() : await accept();
        expect(winner.statusCode, winner.body).toBe(200);
        expect(loser.statusCode, loser.body).toBe(404);
        const db = identity.spaces.openActiveLedger(space.spaceId);
        try {
          expect(db.prepare('SELECT state FROM space_invites').pluck().get()).toBe(
            first === 'accept' ? 'accepted' : 'revoked',
          );
          expect(db.prepare('SELECT COUNT(*) FROM space_members').pluck().get()).toBe(
            first === 'accept' ? 2 : 1,
          );
          expect(db.prepare('SELECT COUNT(*) FROM space_audit').pluck().get()).toBe(3);
        } finally {
          db.close();
        }
      } finally {
        await second.close();
        identity.close();
      }
    },
  );
});

describe('current membership and ownership', () => {
  it('prevents managing oneself and keeps membership operations exclusive to the space owner', async () => {
    const space = await f.create();
    const member = await f.join(space);
    const base = spaces + '/' + space.spaceId;
    const self = base + '/members/' + f.owner.userId + '/actions';
    const target = { memberId: f.owner.userId, targetGrantId: space.grantId };
    for (const action of [
      { action: 'role', role: 'editor' },
      { action: 'remove' },
      { action: 'transfer' },
    ]) {
      const res = await f.request(
        f.owner,
        'POST',
        self,
        write(f.owner, space, { ...target, ...action }),
      );
      expect(res.statusCode, res.body).toBe(403);
    }
    const forged = write(f.member, member, { ...target, action: 'remove' });
    expect((await f.request(f.member, 'POST', self, forged)).statusCode).toBe(403);
    const invite = write(f.member, member, { recipientId: f.other.userId });
    expect((await f.request(f.member, 'POST', base + '/invitations', invite)).statusCode).toBe(403);
    expect((await list(f.other)).invitations).toEqual([]);
    expect((await list(f.owner)).spaces).toMatchObject([{ grantId: space.grantId, role: 'owner' }]);
  });

  it('checks the original target grant and rotates it for every change and rejoin', async () => {
    const space = await f.create();
    const member = await f.join(space);
    expect((await change(space, member, 'role', { role: 'owner' })).statusCode).toBe(400);
    expect((await change(space, member, 'remove', { memberId: f.other.userId })).statusCode).toBe(
      400,
    );
    expect((await change(space, member, 'role', { role: 'editor' })).statusCode).toBe(409);
    const operationId = randomUUID();
    const downgrade = () => change(space, member, 'role', { role: 'viewer', operationId });
    const changed = await downgrade();
    expect(changed.statusCode, changed.body).toBe(200);
    expect((await downgrade()).json()).toEqual(changed.json());
    const viewer = (await list(f.member)).spaces[0] as Grant;
    expect(viewer.grantId).not.toBe(member.grantId);
    expect(changed.json()).toMatchObject({ targetGrantId: viewer.grantId, role: 'viewer' });
    expect((await act(f.member, member, 'leave')).statusCode).toBe(409);
    expect((await change(space, member, 'remove')).statusCode).toBe(409);
    expect((await change(space, viewer, 'remove')).statusCode).toBe(200);
    expect((await act(f.member, viewer, 'leave')).statusCode).toBe(404);
    const returned = await f.join(space, f.member, 'viewer');
    expect(returned.grantId).not.toBe(viewer.grantId);
    expect((await change(space, viewer, 'remove')).statusCode).toBe(409);
    expect((await act(f.member, returned, 'leave')).statusCode).toBe(200);
    expect((await list(f.member)).spaces).toEqual([]);
  });

  it('limits decisions to the owner and the designated recipient, including after a grant change', async () => {
    const space = await f.create();
    const member = await f.join(space);
    const other = await f.join(space, f.other, 'viewer');
    const operationId = randomUUID();
    const { transferId } = (await change(space, member, 'transfer', { operationId })).json();
    expect((await list(f.member)).spaces[0].transferId).toBe(transferId);
    expect((await list(f.other)).spaces[0].transferId).not.toBe(transferId);
    expect((await change(space, member, 'transfer')).statusCode).toBe(409);
    // Wrong recipient must fail authorization even on an otherwise colliding operation.
    expect(
      (await act(f.other, other, 'accept-transfer', { transferId, operationId })).statusCode,
    ).toBe(403);
    expect((await act(f.member, member, 'cancel-transfer', { transferId })).statusCode).toBe(403);
    const declineId = randomUUID();
    const decline = () =>
      act(f.member, member, 'decline-transfer', { transferId, operationId: declineId });
    expect((await decline()).statusCode).toBe(200);
    expect((await decline()).statusCode).toBe(200);
    expect((await act(f.member, member, 'accept-transfer', { transferId })).statusCode).toBe(404);
    const second = (await change(space, member, 'transfer')).json();
    expect(
      (await act(f.owner, space, 'cancel-transfer', { transferId: second.transferId })).statusCode,
    ).toBe(200);
    const third = (await change(space, member, 'transfer')).json();
    expect((await change(space, member, 'role', { role: 'viewer' })).statusCode).toBe(200);
    expect((await roster(space)).json().transfer).toBeNull();
    const viewer = (await list(f.member)).spaces[0] as Grant;
    expect(
      (await act(f.member, viewer, 'accept-transfer', { transferId: third.transferId })).statusCode,
    ).toBe(404);
    expect((await change(space, viewer, 'transfer')).statusCode).toBe(200);
    expect((await act(f.member, viewer, 'leave')).statusCode).toBe(200);
    expect((await roster(space)).json().transfer).toBeNull();
  });

  it('transfers sole ownership atomically, closes invitations and invalidates both prior grants', async () => {
    const space = await f.create();
    const member = await f.join(space, f.member, 'viewer');
    const { invitationId } = await offer(space, f.other);
    const { transferId } = (await change(space, member, 'transfer')).json();
    const operationId = randomUUID();
    const accept = () => act(f.member, member, 'accept-transfer', { transferId, operationId });
    const db = f.identity.spaces.openActiveLedger(space.spaceId);
    try {
      db.exec(
        "CREATE TRIGGER fail_audit BEFORE INSERT ON space_audit BEGIN SELECT RAISE(ABORT, 'failure'); END",
      );
      expect((await accept()).statusCode).toBe(503);
      db.exec('DROP TRIGGER fail_audit');
      expect(
        db.prepare("SELECT grant_id FROM space_members WHERE role = 'owner'").pluck().get(),
      ).toBe(space.grantId);
      expect(db.prepare('SELECT state FROM space_transfers').pluck().get()).toBe('pending');
      expect((await list(f.other)).invitations).toHaveLength(1);
      const success = await accept();
      expect(success.statusCode, success.body).toBe(200);
      expect((await accept()).statusCode).toBe(409);
      expect((await respond(space, invitationId, 'accept', f.other)).statusCode).toBe(404);
      const owner = (await list(f.member)).spaces[0] as Grant;
      const editor = (await list(f.owner)).spaces[0] as Grant;
      expect(owner.role).toBe('owner');
      expect(editor.role).toBe('editor');
      expect(owner.grantId).not.toBe(member.grantId);
      expect(editor.grantId).not.toBe(space.grantId);
      expect(success.json()).toMatchObject({ grantId: owner.grantId, role: 'owner' });
      expect((await roster(editor)).statusCode).toBe(403);
      expect((await roster(owner, f.member)).statusCode).toBe(200);
      expect(
        db.prepare("SELECT COUNT(*) FROM space_members WHERE role = 'owner'").pluck().get(),
      ).toBe(1);
      expect(
        db
          .prepare('SELECT COUNT(*) FROM space_audit WHERE operation_id = ?')
          .pluck()
          .get(operationId),
      ).toBe(1);
    } finally {
      db.close();
    }
  });

  it('protects the last owner and archives only after explicit confirmation when alone', async () => {
    const space = await f.create();
    const member = await f.join(space);
    const { invitationId } = await offer(space, f.other);
    expect((await act(f.owner, space, 'leave')).statusCode).toBe(403);
    expect((await act(f.member, member, 'archive', { confirm: true })).statusCode).toBe(403);
    expect((await act(f.owner, space, 'archive', { confirm: true })).statusCode).toBe(409);
    expect((await act(f.member, member, 'leave')).statusCode).toBe(200);
    expect((await act(f.owner, space, 'archive')).statusCode).toBe(400);
    const db = f.identity.spaces.openActiveLedger(space.spaceId);
    try {
      const archive = () => act(f.owner, space, 'archive', { confirm: true });
      expect((await archive()).statusCode).toBe(200);
      expect((await archive()).statusCode).toBe(404);
      expect((await roster(space)).statusCode).toBe(404);
      expect((await respond(space, invitationId, 'accept', f.other)).statusCode).toBe(404);
      expect((await list(f.owner)).spaces).toEqual([]);
      expect((await list(f.other)).invitations).toEqual([]);
      expect(db.prepare('SELECT state FROM space_meta').pluck().get()).toBe('archived');
      expect(db.prepare('SELECT COUNT(*) FROM space_members').pluck().get()).toBe(0);
      expect(
        db.prepare("SELECT COUNT(*) FROM space_invites WHERE state = 'pending'").pluck().get(),
      ).toBe(0);
      expect(db.prepare('SELECT COUNT(*) FROM space_audit').pluck().get()).toBe(6);
    } finally {
      db.close();
    }
  });
});
