import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, expect } from 'vitest';
import { buildApp } from '../../src/app.js';
import { loadConfig, type AppConfig } from '../../src/config.js';
import { initializeDatabase, openDatabase, type Db } from '../../src/db/index.js';
import { openIdentityStore, type IdentityStore } from '../../src/identity/store.js';
import { SESSION_COOKIE } from '../../src/plugins/auth.js';

export interface FamilyUser {
  userId: string;
  cookie: string;
}
export interface FamilyGrant {
  spaceId: string;
  grantId: string;
  role: 'owner' | 'viewer' | 'editor';
}

export function write<T extends Record<string, unknown> = Record<never, never>>(
  user: FamilyUser,
  space: Pick<FamilyGrant, 'spaceId' | 'grantId'>,
  extra?: T,
) {
  return {
    expectedUserId: user.userId,
    spaceId: space.spaceId,
    grantId: space.grantId,
    operationId: randomUUID() as string,
    ...extra,
  };
}

const base = '/api/v1/spaces';
const password = 'fixture-password';

class FamilyFixture {
  now = Date.UTC(2026, 11, 15, 4);
  readonly root = mkdtempSync(join(tmpdir(), 'jizhang-family-'));
  readonly config: AppConfig = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    DATA_DIR: join(this.root, 'data'),
    JIZHANG_USERNAME: 'owner',
    JIZHANG_PASSWORD_HASH: 'fixture-hash',
    JIZHANG_AI_ENCRYPTION_KEY: 'ab'.repeat(32),
  });
  readonly db: Db = openDatabase(this.config);
  identity!: IdentityStore;
  app!: FastifyInstance;
  owner!: FamilyUser;
  member!: FamilyUser;
  other!: FamilyUser;

  signIn(userId: string): FamilyUser {
    const session = this.identity.authService.createSession(userId);
    if (!session.ok) throw new Error('Expected an active test account');
    return { userId, cookie: SESSION_COOKIE + '=' + session.token };
  }

  async open() {
    initializeDatabase(this.db, null);
    const now = () => this.now;
    this.identity = openIdentityStore({ config: this.config, legacyDb: this.db, now });
    const ownerId = await this.identity.bootstrapPassword('owner', password);
    const register = async (name: string) => {
      const invitation = this.identity.createInvitation(ownerId);
      return this.signIn((await this.identity.register(name, password, invitation.code)).id);
    };
    this.owner = this.signIn(ownerId);
    this.member = await register('member');
    this.other = await register('other');
    this.app = buildApp({ config: this.config, db: this.db, identityStore: this.identity, now });
    await this.app.ready();
  }

  request(
    user: FamilyUser,
    method: 'GET' | 'POST' | 'PATCH' | 'DELETE' | 'PUT',
    url: string,
    payload?: Record<string, unknown>,
  ) {
    return this.app.inject({
      method,
      url,
      headers: { cookie: user.cookie, 'x-requested-with': 'fetch' },
      ...(payload === undefined ? {} : { payload }),
    });
  }

  async create(user = this.owner, name = '家庭'): Promise<FamilyGrant> {
    const response = await this.request(user, 'POST', base, {
      operationId: randomUUID(),
      expectedUserId: user.userId,
      name,
    });
    expect(response.statusCode, response.body).toBe(201);
    return response.json<FamilyGrant>();
  }

  async join(
    space: FamilyGrant,
    user = this.member,
    role: 'editor' | 'viewer' = 'editor',
    owner = this.owner,
  ): Promise<FamilyGrant> {
    const url = base + '/' + space.spaceId + '/invitations';
    const sent = await this.request(
      owner,
      'POST',
      url,
      write(owner, space, { recipientId: user.userId, role }),
    );
    expect(sent.statusCode, sent.body).toBe(201);
    const { invitationId } = sent.json<{ invitationId: string }>();
    const joined = await this.request(user, 'POST', url + '/' + invitationId + '/actions', {
      expectedUserId: user.userId,
      spaceId: space.spaceId,
      operationId: randomUUID(),
      invitationId,
      action: 'accept',
    });
    expect(joined.statusCode, joined.body).toBe(200);
    return joined.json<FamilyGrant>();
  }

  async close() {
    await this.app?.close();
    this.identity?.close();
    this.db.close();
    rmSync(this.root, { recursive: true, force: true });
  }
}

export function useFamilySpace() {
  let fixture: FamilyFixture;
  beforeEach(async () => {
    fixture = new FamilyFixture();
    await fixture.open();
  });
  afterEach(async () => {
    await fixture.close();
  });
  // The reference captured by a suite stays stable while each test gets fresh files.
  return new Proxy({} as FamilyFixture, {
    get: (_, key) => Reflect.get(fixture, key),
    set: (_, key, value) => Reflect.set(fixture, key, value),
  });
}
