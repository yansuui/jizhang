import { randomUUID } from 'node:crypto';
import { MS_PER_DAY } from '../services/password.js';
import {
  audit,
  conflict,
  forbidden,
  invalid,
  missing,
  onlyFields,
  WRITE_FIELDS,
  type SpaceActor,
  type SpaceContext,
  type SpaceWrite,
} from './access.js';
import { SPACE_ID } from './ledger.js';

type MemberRole = 'editor' | 'viewer';

function roleOf(value: unknown): MemberRole {
  if (value !== 'editor' && value !== 'viewer') return invalid();
  return value;
}

function uuid(value: unknown): string {
  if (typeof value !== 'string' || !SPACE_ID.test(value)) return invalid();
  return value;
}

// Invoked after owner authorization. Neither this view nor an invitation needs
// the users table, login names or account details from the identity database.
export function members(ctx: SpaceContext) {
  const { db, now, grantId } = ctx;
  return {
    members: db
      .prepare(
        `SELECT user_id AS userId, grant_id AS grantId, role FROM space_members
       ORDER BY role = 'owner' DESC, user_id`,
      )
      .all(),
    invitations: db
      .prepare(
        `SELECT id AS invitationId, recipient_id AS recipientId, role, expires_at AS expiresAt
       FROM space_invites WHERE issuer_grant_id = ? AND state = 'pending' AND expires_at > ?
       ORDER BY expires_at, id`,
      )
      .all(grantId, now),
    transfer:
      db
        .prepare(
          `SELECT id AS transferId, recipient_grant_id AS targetGrantId FROM space_transfers
       WHERE owner_grant_id = ? AND state = 'pending'`,
        )
        .get(grantId) ?? null,
  };
}

export function invite(ctx: SpaceContext, body: SpaceWrite) {
  onlyFields(body, [...WRITE_FIELDS, 'recipientId', 'role']);
  const recipientId = uuid(body.recipientId);
  const role = body.role === undefined ? 'viewer' : roleOf(body.role);
  const { db, grantId, now } = ctx;
  if (!ctx.activeUser(recipientId)) return missing();
  if (db.prepare('SELECT 1 FROM space_members WHERE user_id = ?').get(recipientId))
    return conflict();
  // Retire the previous offer and acquire its unique slot in the same transaction.
  db.prepare(
    `UPDATE space_invites SET state = 'expired'
     WHERE recipient_id = ? AND state = 'pending' AND expires_at <= ?`,
  ).run(recipientId, now);
  const invitationId = randomUUID();
  const expiresAt = now + 7 * MS_PER_DAY;
  const created = db
    .prepare(
      `INSERT INTO space_invites (id, issuer_grant_id, recipient_id, role, expires_at, state)
     VALUES (?, ?, ?, ?, ?, 'pending')
     ON CONFLICT(recipient_id) WHERE state = 'pending' DO NOTHING`,
    )
    .run(invitationId, grantId, recipientId, role, expiresAt);
  if (created.changes !== 1) return conflict();
  audit(ctx, 'invite', invitationId, body.operationId, grantId, role);
  return { invitationId, role, expiresAt };
}

export function revokeInvite(ctx: SpaceContext, id: string, body: SpaceWrite) {
  onlyFields(body, [...WRITE_FIELDS, 'invitationId', 'action']);
  if (body.action !== 'revoke' || body.invitationId !== id) return invalid();
  const result = ctx.db
    .prepare(
      `UPDATE space_invites SET state = 'revoked'
     WHERE id = ? AND issuer_grant_id = ? AND state = 'pending' AND expires_at > ?`,
    )
    .run(id, ctx.grantId, ctx.now);
  if (result.changes !== 1) return missing();
  audit(ctx, 'revoke-invite', id, body.operationId, ctx.grantId);
  return { invitationId: id, state: 'revoked' };
}

export function respondToInvite(ctx: SpaceActor, id: string, body: SpaceWrite) {
  onlyFields(body, ['spaceId', 'operationId', 'expectedUserId', 'invitationId', 'action']);
  if (body.invitationId !== id || (body.action !== 'accept' && body.action !== 'decline'))
    return invalid();
  const { db, userId, now } = ctx;
  const state = body.action === 'accept' ? 'accepted' : 'declined';
  const role = db
    .prepare(
      `UPDATE space_invites SET state = ?
     WHERE id = ? AND recipient_id = ? AND state = 'pending' AND expires_at > ?
       AND EXISTS (SELECT 1 FROM space_members WHERE role = 'owner' AND grant_id = issuer_grant_id)
       AND NOT EXISTS (SELECT 1 FROM space_members WHERE user_id = recipient_id)
     RETURNING role`,
    )
    .pluck()
    .get(state, id, userId, now) as MemberRole | undefined;
  if (!role) return missing();
  if (state === 'declined') {
    audit(ctx, 'decline-invite', id, body.operationId, null);
    return { invitationId: id, state };
  }
  const grantId = randomUUID();
  db.prepare('INSERT INTO space_members (user_id, grant_id, role) VALUES (?, ?, ?)').run(
    userId,
    grantId,
    role,
  );
  audit(ctx, 'join', id, body.operationId, grantId, role);
  return { grantId, role };
}

// Retire any proposal tied to a grant before deleting it or changing its role.
function closePending(ctx: SpaceContext, userId: string, grantId: string) {
  ctx.db
    .prepare(
      `UPDATE space_transfers SET state = 'revoked' WHERE state = 'pending'
     AND (owner_grant_id = ? OR recipient_grant_id = ?)`,
    )
    .run(grantId, grantId);
  ctx.db
    .prepare(
      `UPDATE space_invites SET state = 'revoked' WHERE state = 'pending'
     AND (issuer_grant_id = ? OR recipient_id = ?)`,
    )
    .run(grantId, userId);
}

function remove(ctx: SpaceContext, userId: string, grantId: string, operationId: string) {
  closePending(ctx, userId, grantId);
  const result = ctx.db
    .prepare("DELETE FROM space_members WHERE user_id = ? AND grant_id = ? AND role <> 'owner'")
    .run(userId, grantId);
  if (result.changes !== 1) return conflict();
  const event = userId === ctx.userId ? 'leave' : 'remove';
  audit(ctx, event, userId, operationId, ctx.grantId);
  return { memberId: userId, removed: true };
}

export function changeMember(ctx: SpaceContext, id: string, body: SpaceWrite) {
  const fields = [...WRITE_FIELDS, 'action', 'memberId', 'targetGrantId'];
  onlyFields(body, body.action === 'role' ? [...fields, 'role'] : fields);
  if (body.memberId !== id) return invalid();
  if (ctx.userId === id) return forbidden();
  const oldGrant = uuid(body.targetGrantId);
  const { db, grantId } = ctx;
  const target = db
    .prepare('SELECT grant_id, role FROM space_members WHERE user_id = ?')
    .get(id) as { grant_id: string; role: string } | undefined;
  if (!target || !ctx.activeUser(id)) return missing();
  if (target.grant_id !== oldGrant) return conflict();
  if (body.action === 'remove') return remove(ctx, id, oldGrant, body.operationId);
  if (body.action === 'role') {
    const role = roleOf(body.role);
    if (target.role === role) return conflict();
    closePending(ctx, id, oldGrant);
    const targetGrantId = randomUUID();
    db.prepare('UPDATE space_members SET grant_id = ?, role = ? WHERE grant_id = ?').run(
      targetGrantId,
      role,
      oldGrant,
    );
    audit(ctx, 'role', id, body.operationId, grantId, role);
    return { memberId: id, targetGrantId, role };
  }
  if (body.action !== 'transfer') return invalid();
  const transferId = randomUUID();
  const proposed = db
    .prepare(
      `INSERT INTO space_transfers (id, owner_grant_id, recipient_grant_id, state)
     VALUES (?, ?, ?, 'pending') ON CONFLICT(state) WHERE state = 'pending' DO NOTHING`,
    )
    .run(transferId, grantId, oldGrant);
  if (proposed.changes !== 1) return conflict();
  audit(ctx, 'transfer', transferId, body.operationId, grantId);
  return { transferId };
}

function requireActionRole(ctx: SpaceContext, body: SpaceWrite) {
  switch (body.action) {
    case 'archive':
    case 'cancel-transfer':
      if (ctx.role !== 'owner') return forbidden();
      return;
    case 'leave':
    case 'accept-transfer':
    case 'decline-transfer':
      if (ctx.role === 'owner') return forbidden();
      return;
    default:
      return invalid();
  }
}

// A transfer decision is restricted to one member, even before checking for an
// operation collision. A prior decline may be confirmed by the same grant only.
export function authorizeSpaceAction(ctx: SpaceContext, body: SpaceWrite) {
  requireActionRole(ctx, body);
  if (body.action !== 'accept-transfer' && body.action !== 'decline-transfer') return;
  const transfer = ctx.db
    .prepare('SELECT state, recipient_grant_id FROM space_transfers WHERE id = ?')
    .get(uuid(body.transferId)) as { state: string; recipient_grant_id: string } | undefined;
  if (!transfer) return missing();
  if (transfer.state === 'pending') {
    if (transfer.recipient_grant_id !== ctx.grantId) return forbidden();
  } else if (
    transfer.state !== 'declined' ||
    transfer.recipient_grant_id !== ctx.grantId ||
    body.action !== 'decline-transfer'
  ) {
    return missing();
  }
}

export function spaceAction(ctx: SpaceContext, body: SpaceWrite) {
  requireActionRole(ctx, body);
  const { db, grantId, userId, spaceId } = ctx;
  if (body.action === 'leave') {
    onlyFields(body, [...WRITE_FIELDS, 'action']);
    return remove(ctx, userId, grantId, body.operationId);
  }
  if (body.action === 'archive') {
    onlyFields(body, [...WRITE_FIELDS, 'action', 'confirm']);
    if (body.confirm !== true) return invalid();
    if (db.prepare('SELECT 1 FROM space_members WHERE user_id <> ?').get(userId)) return conflict();
    closePending(ctx, userId, grantId);
    db.prepare('DELETE FROM space_members WHERE grant_id = ?').run(grantId);
    db.exec("UPDATE space_meta SET state = 'archived'");
    audit(ctx, 'archive', spaceId, body.operationId, grantId, ctx.role);
    return { state: 'archived' };
  }

  onlyFields(body, [...WRITE_FIELDS, 'action', 'transferId']);
  const transferId = uuid(body.transferId);
  const transfer = db
    .prepare(
      `SELECT t.owner_grant_id, t.recipient_grant_id, o.user_id AS ownerId, r.user_id AS recipientId
     FROM space_transfers t JOIN space_members o ON o.grant_id = t.owner_grant_id AND o.role = 'owner'
     JOIN space_members r ON r.grant_id = t.recipient_grant_id AND r.role <> 'owner'
     WHERE t.id = ? AND t.state = 'pending'`,
    )
    .get(transferId) as
    | {
        owner_grant_id: string;
        recipient_grant_id: string;
        ownerId: string;
        recipientId: string;
      }
    | undefined;
  if (!transfer || !ctx.activeUser(transfer.ownerId) || !ctx.activeUser(transfer.recipientId))
    return missing();
  const cancel = body.action === 'cancel-transfer';
  if ((cancel ? transfer.owner_grant_id : transfer.recipient_grant_id) !== grantId)
    return forbidden();
  const state = cancel ? 'revoked' : body.action === 'decline-transfer' ? 'declined' : 'accepted';
  db.prepare('UPDATE space_transfers SET state = ? WHERE id = ?').run(state, transferId);
  if (state !== 'accepted') {
    audit(
      ctx,
      cancel ? 'cancel-transfer' : 'decline-transfer',
      transferId,
      body.operationId,
      grantId,
    );
    return { transferId, state };
  }
  closePending(ctx, transfer.ownerId, transfer.owner_grant_id);
  // The partial unique index requires demotion first. Both updates are inside
  // the same IMMEDIATE transaction, so no reader can see an ownerless space.
  const change = db.prepare('UPDATE space_members SET role = ?, grant_id = ? WHERE grant_id = ?');
  const nextGrant = randomUUID();
  if (
    change.run('editor', randomUUID(), transfer.owner_grant_id).changes !== 1 ||
    change.run('owner', nextGrant, grantId).changes !== 1
  )
    return conflict();
  audit(ctx, 'accept-transfer', transferId, body.operationId, grantId, 'owner');
  return { grantId: nextGrant, role: 'owner' };
}
