import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { Worker } from 'node:worker_threads';
import { describe, expect, it, vi } from 'vitest';
import { SpaceRequest } from '../src/spaces/context.js';
import { useFamilySpace, write } from './helpers/family-space.js';

const f = useFamilySpace();

// better-sqlite3 blocks the caller while waiting for BEGIN IMMEDIATE. A worker
// can commit independently of the Fastify event loop. Wait for the authorized
// handler to enter run() before allowing that commit, including in slow CI.
async function race<T>(
  spaceId: string,
  change: 'remove' | 'signout' | 'revoke',
  send: () => Promise<T>,
) {
  const ledger = f.identity.spaces.openActiveLedger(spaceId);
  const file = ledger.name;
  ledger.close();
  const gate = new Int32Array(new SharedArrayBuffer(4));
  const worker = new Worker(
    `
    const {parentPort,workerData}=require('node:worker_threads');
    const Database=require('better-sqlite3');
    const {file,identity,userId,gate,change}=workerData;
    const db=new Database(file,{fileMustExist:true});
    db.exec('BEGIN IMMEDIATE');
    if(change==='remove')db.prepare('DELETE FROM space_members WHERE user_id=?').run(userId);
    if(change==='revoke')db.prepare("UPDATE space_invites SET state='revoked' WHERE recipient_id=? AND state='pending'").run(userId);
    parentPort.postMessage('locked');
    if(Atomics.wait(gate,0,0,5000)==='timed-out')throw new Error('No authorized request reached the writer');
    Atomics.wait(gate,0,1,60);
    if(change==='signout'){
      const users=new Database(identity,{fileMustExist:true});
      users.prepare('DELETE FROM sessions WHERE user_id=?').run(userId);
      users.close();
    }
    db.exec('COMMIT');
    db.close();
    parentPort.postMessage('committed');
  `,
    {
      eval: true,
      workerData: { file, identity: f.identity.db.name, userId: f.member.userId, gate, change },
    },
  );
  const original = SpaceRequest.prototype.run;
  const spy = vi.spyOn(SpaceRequest.prototype, 'run');
  try {
    await once(worker, 'message');
    spy.mockImplementationOnce(function (this: SpaceRequest, writing, work) {
      expect(writing).toBe(true);
      Atomics.store(gate, 0, 1);
      Atomics.notify(gate, 0);
      return original.call(this, writing, work);
    });
    const [result, [status]] = await Promise.all([send(), once(worker, 'message')]);
    expect(status).toBe('committed');
    expect(spy).toHaveBeenCalledOnce();
    return result;
  } finally {
    spy.mockRestore();
    await worker.terminate();
  }
}

describe('concurrent changes while a shared request waits for the writer', () => {
  it.each([
    ['remove', 404],
    ['signout', 401],
  ] as const)('rechecks %s before a bill and its receipt can commit', async (change, code) => {
    const space = await f.create();
    const editor = await f.join(space);
    const payload = write(f.member, editor, {
      type: 0,
      accountId: 'builtin-default-account',
      categoryId: 'builtin-expense-food',
      amountCents: 1800,
      note: '晚餐',
      date: f.now,
    });
    const result = await race(space.spaceId, change, async () =>
      f.request(f.member, 'POST', '/api/v1/spaces/' + space.spaceId + '/transactions', payload),
    );
    expect(result.statusCode, result.body).toBe(code);
    const check = f.identity.spaces.openActiveLedger(space.spaceId);
    try {
      for (const table of ['transactions', 'financial_operations'])
        expect(
          check
            .prepare('SELECT count(*) FROM ' + table)
            .pluck()
            .get(),
        ).toBe(0);
      expect(
        check.prepare('SELECT 1 FROM space_audit WHERE operation_id=?').get(payload.operationId),
      ).toBeUndefined();
    } finally {
      check.close();
    }
  });

  it('cannot accept an invitation revoked by the preceding writer', async () => {
    const space = await f.create();
    const url = '/api/v1/spaces/' + space.spaceId + '/invitations';
    const offer = await f.request(
      f.owner,
      'POST',
      url,
      write(f.owner, space, { recipientId: f.member.userId }),
    );
    expect(offer.statusCode).toBe(201);
    const { invitationId } = offer.json<{ invitationId: string }>();
    const payload = {
      expectedUserId: f.member.userId,
      spaceId: space.spaceId,
      operationId: randomUUID(),
      invitationId,
      action: 'accept',
    };
    const result = await race(space.spaceId, 'revoke', async () =>
      f.request(f.member, 'POST', url + '/' + invitationId + '/actions', payload),
    );
    expect(result.statusCode, result.body).toBe(404);
    expect((await f.request(f.member, 'GET', '/api/v1/spaces')).json()).toEqual({
      userId: f.member.userId,
      spaces: [],
      invitations: [],
    });
  });
});
