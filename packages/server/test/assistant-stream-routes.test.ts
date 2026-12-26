import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AiConfigService } from '../src/services/ai-config-service.js';
import { AuthService } from '../src/services/auth-service.js';
import type { AssistantGenerationSnapshot } from '../src/services/assistant-stream-types.js';
import type { AssistantMessageDto } from '../src/services/assistant-types.js';
import { AssistantToolRegistry } from '../src/services/assistant-tool-registry.js';

const USERNAME = 'quiz';
const PASSWORD = 'correct horse battery staple';
const CSRF = { 'x-requested-with': 'fetch' };
const KEY = 'ab'.repeat(32);
/** Stable hash-derived id of the ready `category-merge` plan that `seedOrganizationMerges`
 * produces (`actionId()` truncates sha256({kind,sourceId,targetId}) to 24 hex chars). The
 * nested provider call in `organization.apply.prepare` is gated on transaction text, which
 * no live row supplies, so the test must select the action explicitly to reach the nested
 * request; an empty `actionIds` list falls back to every ready action and would never call
 * the provider here. */
const ORG_READY_ACTION_ID = '22930e7f86f4c13aa9c19ea8';
const NOW = Date.UTC(2026, 8, 22, 12);

let db: Db;
let app: FastifyInstance;
let cookie: string;
let testDataDir: string;
/** Injectable wall clock: the runner's deadline arithmetic uses `this.now`, so tests can
 * advance it across a nested provider request without waiting 180 s of real time. */
let currentNow: number;

/** One provider turn the mock is expected to serve. */
type Turn =
  | { readonly kind: 'envelope'; readonly value: unknown }
  | { readonly kind: 'native-responses'; readonly value: unknown }
  | { readonly kind: 'gated-envelope'; readonly value: unknown; readonly gate: Promise<void> }
  | {
      readonly kind: 'sse';
      readonly chunks: readonly string[];
      /** Frames written before `gate` resolves, so a test can observe partial progress. */
      readonly head?: readonly string[];
      readonly contentType?: string;
      /** Resolved before the remaining chunks are written. */
      readonly gate?: Promise<void>;
    }
  | { readonly kind: 'status'; readonly status: number };

let turns: Turn[] = [];
let providerBodies: unknown[] = [];
let spendingGate: Promise<void> | undefined;
let spendingSignal: AbortSignal | undefined;

function envelope(message: string, extra: Record<string, unknown> = {}): string {
  return JSON.stringify({ message, toolCall: null, clarification: null, ...extra });
}

function deltaFrame(content: string, finish: string | null = null): string {
  const choice: Record<string, unknown> = { index: 0, delta: { content } };
  if (finish !== null) choice['finish_reason'] = finish;
  return `data: ${JSON.stringify({ choices: [choice] })}\n\n`;
}

/** Envelope delivered as a well-formed Chat-completions SSE reply. */
function sseEnvelope(message: string, extra: Record<string, unknown> = {}): string[] {
  return [deltaFrame(envelope(message, extra)), deltaFrame('', 'stop'), 'data: [DONE]\n\n'];
}

function bufferedEnvelope(value: unknown): Turn {
  return { kind: 'envelope', value };
}

function nativeFrame(type: string, fields: Record<string, unknown>): string {
  return `event: ${type}\ndata: ${JSON.stringify({ type, ...fields })}\n\n`;
}

function nativeResponseFrames(value: unknown): string[] {
  const payload = value as { status?: string; output?: Record<string, unknown>[] };
  const status = payload.status ?? 'completed';
  // A failed terminal is not a sequence of successful text deltas followed by failure.
  if (status !== 'completed') return [nativeFrame(status === 'incomplete' ? 'response.incomplete' : 'response.failed', {
    response: { ...payload, id: 'native_response', status },
  })];
  const output: (Record<string, unknown> & { id: string })[] = (payload.output ?? []).map((entry, index) => ({ ...entry, id: `native_item_${index}` }));
  const frames = [nativeFrame('response.created', { response: { id: 'native_response', status: 'in_progress', output: [] } })];
  for (const [index, entry] of output.entries()) {
    if (entry['type'] === 'reasoning') {
      frames.push(nativeFrame('response.output_item.added', { output_index: index, item: { ...entry, summary: [] } }),
        nativeFrame('response.output_item.done', { output_index: index, item: entry }));
      continue;
    }
    frames.push(nativeFrame('response.output_item.added', { output_index: index,
      item: { ...entry, status: 'in_progress', content: [] } }));
    for (const [contentIndex, part] of (entry['content'] as Record<string, unknown>[]).entries()) {
      const identity = { item_id: entry.id, output_index: index, content_index: contentIndex };
      frames.push(nativeFrame('response.content_part.added', { ...identity,
        part: { type: 'output_text', text: '', annotations: [] } }),
      nativeFrame('response.output_text.delta', { ...identity, delta: part['text'] }),
      nativeFrame('response.output_text.done', { ...identity, text: part['text'] }),
      nativeFrame('response.content_part.done', { ...identity, part }));
    }
    frames.push(nativeFrame('response.output_item.done', { output_index: index, item: entry }));
  }
  frames.push(nativeFrame('response.completed', { response: { ...payload, id: 'native_response', status: 'completed', output } }));
  return frames;
}

function nativeOutput(text: string, status = 'completed') {
  return { status, output: [
    { type: 'reasoning', summary: [] },
    { type: 'message', role: 'assistant', status: 'completed', phase: 'commentary', content: [
      { type: 'output_text', text: 'INTERMEDIATE_PROVIDER_COMMENTARY' },
    ] },
    { type: 'message', role: 'assistant', status: 'completed', phase: 'final_answer', content: [{ type: 'output_text', text }] },
  ] };
}

function gatedNative(text: string, partialText: string, gate: Promise<void>, fail = false): Extract<Turn, { kind: 'sse' }> {
  const raw = envelope(text);
  const frames = nativeResponseFrames(nativeOutput(raw));
  const position = frames.findIndex((frame) => frame.includes('"type":"response.output_text.delta"') && frame.includes('"item_id":"native_item_2"'));
  const split = raw.indexOf(partialText) + partialText.length;
  if (position < 0 || split < partialText.length) throw new Error('invalid gated native fixture');
  const identity = { item_id: 'native_item_2', output_index: 2, content_index: 0 };
  return { kind: 'sse', gate,
    head: [...frames.slice(0, position), nativeFrame('response.output_text.delta', { ...identity, delta: raw.slice(0, split) })],
    chunks: fail ? [nativeFrame('response.failed', { response: { id: 'native_response', status: 'failed', output: [],
      error: { code: 'server_error', message: 'PRIVATE_UPSTREAM_ERROR' } } })]
      : [nativeFrame('response.output_text.delta', { ...identity, delta: raw.slice(split) }), ...frames.slice(position + 1)],
  };
}

function streamingFetch(url: Parameters<typeof fetch>[0], init?: RequestInit): Promise<Response> {
  void url;
  const requestBody = typeof init?.body === 'string' ? JSON.parse(init.body) as Record<string, unknown> : undefined;
  if (requestBody) providerBodies.push(requestBody);
  if (spendingGate && typeof init?.body === 'string' && init.body.includes('本批不可信账单数据和服务端分类事实')) {
    spendingSignal = init.signal ?? undefined;
    const gate = spendingGate;
    return (async () => {
      await gate;
      if (init.signal?.aborted) throw new DOMException('aborted', 'AbortError');
      return new Response(JSON.stringify({ choices: [{ message: { content: JSON.stringify({
        reclassifications: [], tagSuggestions: [], noteSuggestions: [], newCategories: [],
      }) } }] }), { status: 200, headers: { 'content-type': 'application/json' } });
    })();
  }
  const turn = turns.shift();
  if (turn === undefined) throw new Error('no mocked provider turn left');
  if (turn.kind === 'status') return Promise.resolve(new Response('{}', { status: turn.status }));
  if (turn.kind === 'native-responses') {
    if (requestBody?.['stream'] !== true) return Promise.resolve(new Response(JSON.stringify(turn.value), {
      status: 200, headers: { 'content-type': 'application/json' },
    }));
    const nativeBody = new ReadableStream<Uint8Array>({ start(controller) {
      const encoder = new TextEncoder();
      for (const frame of nativeResponseFrames(turn.value)) controller.enqueue(encoder.encode(frame));
      controller.close();
    } });
    return Promise.resolve(new Response(nativeBody, { status: 200, headers: { 'content-type': 'text/event-stream' } }));
  }
  if (turn.kind === 'envelope') return Promise.resolve(new Response(
    JSON.stringify({ choices: [{ message: { content: JSON.stringify(turn.value) } }] }),
    { status: 200, headers: { 'content-type': 'application/json' } },
  ));
  if (turn.kind === 'gated-envelope') {
    return (async () => {
      await turn.gate;
      return new Response(JSON.stringify({ choices: [{ message: { content: JSON.stringify(turn.value) } }] }),
        { status: 200, headers: { 'content-type': 'application/json' } });
    })();
  }
  const encoder = new TextEncoder();
  const body = new ReadableStream<Uint8Array>({
    async start(controller) {
      for (const chunk of turn.head ?? []) controller.enqueue(encoder.encode(chunk));
      if (turn.gate !== undefined) await turn.gate;
      for (const chunk of turn.chunks) controller.enqueue(encoder.encode(chunk));
      controller.close();
    },
  });
  return Promise.resolve(new Response(body, {
    status: 200, headers: { 'content-type': turn.contentType ?? 'text/event-stream' },
  }));
}

function authHeaders(): Record<string, string> {
  return { ...CSRF, Cookie: `${SESSION_COOKIE}=${cookie}` };
}

async function inject(
  method: 'GET' | 'POST' | 'DELETE',
  url: string,
  payload?: Record<string, unknown>,
  includeAuth = true,
): Promise<Awaited<ReturnType<FastifyInstance['inject']>>> {
  return app.inject({
    method,
    url,
    headers: includeAuth ? authHeaders() : CSRF,
    ...(payload === undefined ? {} : { payload }),
  });
}

async function waitForTerminal(conversationId: string, generationId: string): Promise<AssistantGenerationSnapshot> {
  for (let attempt = 0; attempt < 400; attempt += 1) {
    const response = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations/${generationId}`);
    if (response.statusCode !== 200) throw new Error(`Snapshot request failed: ${response.body}`);
    const snapshot = (response.json() as { generation: AssistantGenerationSnapshot }).generation;
    if (['completed', 'failed', 'cancelled', 'interrupted'].includes(snapshot.status)) return snapshot;
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
  throw new Error('generation did not reach a terminal status');
}

async function waitForStatus(
  conversationId: string,
  generationId: string,
  status: string,
): Promise<AssistantGenerationSnapshot> {
  for (let attempt = 0; attempt < 400; attempt += 1) {
    const response = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations/${generationId}`);
    const snapshot = (response.json() as { generation: AssistantGenerationSnapshot }).generation;
    if (snapshot.status === status) return snapshot;
    if (['completed', 'failed', 'cancelled', 'interrupted'].includes(snapshot.status)) return snapshot;
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
  throw new Error(`generation never reached ${status}`);
}

async function waitFor<T>(read: () => Promise<T | null>): Promise<T> {
  for (let attempt = 0; attempt < 400; attempt += 1) {
    const value = await read();
    if (value !== null) return value;
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
  throw new Error('condition was never satisfied');
}

/** Extracts the single clarification the assistant asked on a completed turn. */
function clarificationOf(snapshot: AssistantGenerationSnapshot): {
  id: string;
  options: { id: string; label: string }[];
} {
  const message = snapshot.messages[0] as {
    content: { clarification: { id: string; options: { id: string; label: string }[] } };
  };
  return message.content.clarification;
}

/** The persisted `answered_*` columns of one generation, i.e. whether *its own* question was answered. */
function answerState(generationId: string): { answeredOptionId: string | null; answeredAt: number | null } {
  const row = db
    .prepare('SELECT answered_option_id, answered_at FROM assistant_generations WHERE id = ?')
    .get(generationId) as { answered_option_id: string | null; answered_at: number | null } | undefined;
  if (row === undefined) throw new Error(`generation ${generationId} is missing`);
  return { answeredOptionId: row.answered_option_id, answeredAt: row.answered_at };
}

/** Stored client input, used to prove provenance survives without the source answer columns. */
function storedInput(generationId: string): Record<string, unknown> {
  const row = db.prepare('SELECT input_json FROM assistant_generations WHERE id = ?').get(generationId) as
    | { input_json: string }
    | undefined;
  if (row === undefined) throw new Error(`generation ${generationId} is missing`);
  return JSON.parse(row.input_json) as Record<string, unknown>;
}

async function createConversation(): Promise<string> {
  const response = await inject('POST', '/api/v1/assistant/conversations', { title: 'stream test' });
  return (response.json() as { id: string }).id;
}

async function createGeneration(
  conversationId: string,
  body: Record<string, unknown>,
): Promise<{ statusCode: number; created?: boolean; generation?: AssistantGenerationSnapshot; error?: { code: string } }> {
  const response = await inject('POST', `/api/v1/assistant/conversations/${conversationId}/generations`, body);
  return { statusCode: response.statusCode, ...(response.json() as object) } as never;
}

beforeEach(async () => {
  testDataDir = mkdtempSync(join(tmpdir(), 'assistant-stream-routes-'));
  currentNow = NOW;
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  const config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: USERNAME,
    JIZHANG_PASSWORD_HASH: 'unused',
    JIZHANG_AI_ENCRYPTION_KEY: KEY,
    DATA_DIR: testDataDir,
  });
  const auth = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now: () => currentNow });
  await auth.setPassword(USERNAME, PASSWORD);
  new AiConfigService(db, { aiEncryptionKey: KEY, production: false, now: () => currentNow }).save({
    enabled: true,
    mode: 'chat-completions',
    name: 'stream test provider',
    url: 'https://provider.example.test/v1/chat/completions',
    method: 'POST',
    model: 'test-model',
    timeoutMs: 5_000,
    headers: {},
    auth: { kind: 'bearer' },
    bodyTemplate: null,
    responsePath: 'choices[0].message.content',
    secret: 'test-only-provider-secret',
  });
  turns = [];
  providerBodies = [];
  spendingGate = undefined;
  spendingSignal = undefined;
  app = buildApp({
    config,
    db,
    authService: auth,
    secureCookies: false,
    now: () => currentNow,
    fetchImpl: streamingFetch,
    generationDelayMs: 0,
    generationStepDelayMs: 0,
  });
  const login = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    headers: CSRF,
    payload: { username: USERNAME, password: PASSWORD },
  });
  const setCookie = login.headers['set-cookie'];
  cookie = String(Array.isArray(setCookie) ? setCookie[0] : setCookie).split(';')[0]?.split('=')[1] ?? '';
});

afterEach(async () => {
  await app.close();
  closeDatabase(db);
  rmSync(testDataDir, { recursive: true, force: true });
});

describe('native Responses assistant generation', () => {
  beforeEach(() => {
    new AiConfigService(db, { aiEncryptionKey: KEY, production: false, now: () => currentNow }).save({
      mode: 'responses', url: 'https://provider.example.test/v1/responses', responsePath: 'output_text',
    });
  });

  it('completes a native Responses final answer without persisting commentary or retrying inference', async () => {
    const conversationId = await createConversation();
    turns.push({ kind: 'native-responses', value: nativeOutput(envelope('这是最终回复。')) });
    const input = { version: 1, clientRequestId: 'native_final', input: { type: 'text', text: '查看支出' } };
    const created = await createGeneration(conversationId, input);
    expect(created.statusCode).toBe(202);
    expect(created.generation?.delivery).toBe('stream');
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.messages).toEqual([expect.objectContaining({ content: expect.objectContaining({ text: '这是最终回复。' }) })]);
    const history = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/messages`);
    expect(history.body).not.toContain('INTERMEDIATE_PROVIDER_COMMENTARY');
    const replay = await createGeneration(conversationId, input);
    expect(replay.generation?.id).toBe(created.generation!.id);
    expect(providerBodies).toHaveLength(1);
    expect(providerBodies[0]).toMatchObject({ model: 'test-model', text: { format: { type: 'json_object' } } });
    expect(providerBodies[0]).not.toHaveProperty('messages');
    expect(providerBodies[0]).toHaveProperty('stream', true);
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('saves bracket-led prose as an ordinary answer from a CR-only Responses stream', async () => {
    const conversationId = await createConversation();
    const text = '[摘要] 本月 [支出]';
    const chunks = nativeResponseFrames(nativeOutput(text)).map((frame) => frame.replaceAll('\n', '\r'));
    turns.push({ kind: 'sse', chunks });
    const created = await createGeneration(conversationId, {
      version: 1, clientRequestId: 'native_bracket_cr', input: { type: 'text', text: '查看本月支出' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished).toMatchObject({
      status: 'completed', delivery: 'stream', outcome: 'answer',
      messages: [{ kind: 'text', content: { text } }],
    });
    expect(providerBodies).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('saves an explicit final object followed by prose as one ordinary answer with one inference', async () => {
    const conversationId = await createConversation();
    const raw = envelope('核对后再确认。') + '\n结束';
    turns.push({ kind: 'native-responses', value: nativeOutput(raw) });
    const created = await createGeneration(conversationId, {
      version: 1, clientRequestId: 'native_sufix_answer', input: { type: 'text', text: '查看本月支出' },
    });
    expect(created.statusCode).toBe(202);
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished).toMatchObject({
      status: 'completed', delivery: 'stream', outcome: 'answer',
      messages: [{ kind: 'text', content: { text: '核对后再确认。' } }],
    });
    expect(JSON.stringify(finished.messages)).not.toContain('结束');
    expect(providerBodies).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('recovers an explicit final tool call followed by prose as a pending card with no ledger write', async () => {
    const conversationId = await createConversation();
    const text = envelope('请核对这笔午饭。', { toolCall: { name: 'transaction.create', arguments: {
      type: 'expense', amountCents: 2500, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', date: '2026-09-20', note: 'lunch',
    } } }) + '\n确认后才会入账。';
    turns.push({ kind: 'native-responses', value: nativeOutput(text) });
    const created = await createGeneration(conversationId, {
      version: 1, clientRequestId: 'native_sufix_tool', input: { type: 'text', text: '午饭 25 元' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('pending-confirmation');
    expect(finished.messages).toEqual(expect.arrayContaining([expect.objectContaining({
      content: expect.objectContaining({ card: expect.objectContaining({ toolName: 'transaction.create', status: 'pending' }) }),
    })]));
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 1 });
    expect(providerBodies).toHaveLength(1);
  });

  it('fails an explicit final object followed by a second envelope without pending action or ledger write', async () => {
    const conversationId = await createConversation();
    const raw = envelope('第一段。') + '\n' + envelope('第二段。');
    turns.push({ kind: 'native-responses', value: nativeOutput(raw) });
    const created = await createGeneration(conversationId, {
      version: 1, clientRequestId: 'native_sufix_double', input: { type: 'text', text: '查看本月支出' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('failed');
    expect(JSON.stringify(finished.messages)).not.toContain('第二段');
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    expect(providerBodies).toHaveLength(1);
  });

  it('also recovers a wrapped native Responses answer through the legacy message endpoint', async () => {
    const conversationId = await createConversation();
    turns.push({ kind: 'native-responses', value: nativeOutput('```json\n' + envelope('完整回复。') + '\n```') });
    const response = await inject('POST', `/api/v1/assistant/conversations/${conversationId}/messages`, { text: '查看支出' });
    expect(response.statusCode).toBe(200);
    expect(response.json().items).toEqual(expect.arrayContaining([expect.objectContaining({
      kind: 'text', content: expect.objectContaining({ text: '完整回复。' }),
    })]));
    expect(response.body).not.toContain('INTERMEDIATE_PROVIDER_COMMENTARY');
    expect(providerBodies).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it.each(['```json\n', '前言\n'])('preserves an inner JSON fence inside the actual native message (%s)', async (prefix) => {
    const conversation = await createConversation();
    const text = '内层示例：\n```json\n{}\n```\n真正的外层正文。';
    const raw = prefix + envelope(text) + (prefix.startsWith('```') ? '\n```' : '\n结束');
    turns.push({ kind: 'native-responses', value: nativeOutput(raw) });
    const created = await createGeneration(conversation, { version: 1, clientRequestId: 'native-inner-fence', input: { type: 'text', text: '查看支出' } });
    const finished = await waitForTerminal(conversation, created.generation!.id);
    expect(finished.status).toBe('completed'); expect(finished.outcome).toBe('answer');
    expect(finished.messages).toEqual([expect.objectContaining({ content: expect.objectContaining({ text }) })]);
    expect(providerBodies).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('recovers a fenced native Responses tool turn as a pending card with no ledger write', async () => {
    const conversationId = await createConversation();
    const text = envelope('请核对这笔午饭。', { toolCall: { name: 'transaction.create', arguments: {
      type: 'expense', amountCents: 2500, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', date: '2026-09-20', note: 'lunch',
    } } });
    turns.push({ kind: 'native-responses', value: nativeOutput('```json\n' + text + '\n```') });
    const created = await createGeneration(conversationId, {
      version: 1, clientRequestId: 'native_fenced_tool', input: { type: 'text', text: '午饭 25 元' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('pending-confirmation');
    expect(finished.messages).toEqual(expect.arrayContaining([expect.objectContaining({
      content: expect.objectContaining({ card: expect.objectContaining({ toolName: 'transaction.create', status: 'pending' }) }),
    })]));
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 1 });
    expect(providerBodies).toHaveLength(1);
  });

  it.each(['truncated', 'incomplete', 'invalid-tool'] as const)('keeps invalid native Responses %s output failed without a pending action', async (kind) => {
    const conversationId = await createConversation();
    const text = kind === 'truncated' ? '{"message":"PRIVATE_TRUNCATED_REPLY' : kind === 'invalid-tool'
      ? '```json\n' + envelope('invalid', { toolCall: { name: 'database.drop', arguments: {} } }) + '\n```'
      : envelope('PRIVATE_INCOMPLETE_REPLY');
    turns.push({ kind: 'native-responses', value: nativeOutput(text, kind === 'incomplete' ? 'incomplete' : 'completed') });
    const created = await createGeneration(conversationId, {
      version: 1, clientRequestId: 'native_invalid_' + kind, input: { type: 'text', text: '查看支出' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('failed');
    expect(JSON.stringify(finished.messages)).not.toContain('PRIVATE_');
    expect(JSON.stringify(finished.error)).not.toContain('PRIVATE_');
    if (kind === 'incomplete') expect(JSON.stringify(finished)).not.toContain('PRIVATE_');
    const history = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/messages`);
    expect(history.body).not.toContain('PRIVATE_');
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(providerBodies).toHaveLength(1);
  });

  it('uses the existing daily-review route for a native stream and idempotent replay', async () => {
    const conversation = await createConversation();
    const input = { clientRequestId: 'native-daily-review', date: '2026-09-21', timeZone: 'Asia/Shanghai' };
    turns.push({ kind: 'native-responses', value: nativeOutput(envelope('只读复盘已完成。')) });
    const created = await inject('POST', `/api/v1/assistant/conversations/${conversation}/workspace/daily-review`, input);
    expect(created.statusCode).toBe(202);
    const generation = (created.json() as { generation: AssistantGenerationSnapshot }).generation;
    expect(generation.delivery).toBe('stream');
    const finished = await waitForTerminal(conversation, generation.id);
    expect(finished.status).toBe('completed');
    expect(finished.messages).toEqual([
      expect.objectContaining({ kind: 'result', content: expect.objectContaining({ result: expect.objectContaining({
        toolName: 'daily.review', data: expect.objectContaining({ readOnly: true, date: '2026-09-21', timeZone: 'Asia/Shanghai' }),
      }) }) }),
      expect.objectContaining({ kind: 'text', content: expect.objectContaining({ text: '只读复盘已完成。' }) }),
    ]);
    const replay = await inject('POST', `/api/v1/assistant/conversations/${conversation}/workspace/daily-review`, input);
    expect(replay.statusCode).toBe(200);
    expect((replay.json() as { generation: AssistantGenerationSnapshot }).generation.id).toBe(generation.id);
    expect(providerBodies).toHaveLength(1);
    expect(providerBodies[0]).toHaveProperty('stream', true);
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('stops a native stream after genuine partial text and rejects late finalization', async () => {
    const conversation = await createConversation();
    let release = (): void => undefined;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    const input = { version: 1, clientRequestId: 'native-stop', input: { type: 'text', text: '统计' } };
    turns.push(gatedNative('半途正文，迟到回复', '半途正文', gate));
    try {
      const created = await createGeneration(conversation, input);
      const id = created.generation!.id;
      const partial = await waitFor(async () => {
        const snapshot = (await inject('GET', `/api/v1/assistant/conversations/${conversation}/generations/${id}`)).json() as { generation: AssistantGenerationSnapshot };
        return snapshot.generation.partialMessages.find((message) => message.text.includes('半途正文')) ?? null;
      });
      expect(partial.validated).toBe(false);
      expect((await inject('POST', `/api/v1/assistant/conversations/${conversation}/generations/${id}/cancel`)).statusCode).toBe(200);
      release();
      const finished = await waitForTerminal(conversation, id);
      expect(finished.status).toBe('cancelled'); expect(finished.messages).toHaveLength(0);
      expect((await createGeneration(conversation, input)).generation?.id).toBe(id);
      expect(providerBodies).toHaveLength(1);
      expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
      expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    } finally { release(); }
  });

  it('keeps legal provisional text but no successful message or card after a real mid-stream failure', async () => {
    const conversation = await createConversation();
    let release = (): void => undefined;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    const input = { version: 1, clientRequestId: 'native-mid-failure', input: { type: 'text', text: '统计' } };
    turns.push(gatedNative('先公开正文，后续不应完成', '先公开正文', gate, true));
    try {
      const created = await createGeneration(conversation, input); const id = created.generation!.id;
      await waitFor(async () => {
        const snapshot = (await inject('GET', `/api/v1/assistant/conversations/${conversation}/generations/${id}`)).json() as { generation: AssistantGenerationSnapshot };
        return snapshot.generation.partialMessages.find((message) => message.text.includes('先公开正文')) ?? null;
      });
      release();
      const finished = await waitForTerminal(conversation, id);
      expect(finished.status).toBe('failed'); expect(finished.outcome).toBeNull(); expect(finished.messages).toHaveLength(0);
      expect(finished.partialMessages.some((message) => message.text.includes('先公开正文') && !message.validated)).toBe(true);
      expect(JSON.stringify(finished)).not.toContain('PRIVATE_UPSTREAM_ERROR');
      expect(JSON.stringify(finished)).not.toContain('INTERMEDIATE_PROVIDER_COMMENTARY');
      expect((await createGeneration(conversation, input)).generation?.id).toBe(id);
      expect(providerBodies).toHaveLength(1);
      expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
      expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    } finally { release(); }
  });

  it.each(['error', 'incomplete_details'])('rejects contradictory native completed %s before preparing a write', async (field) => {
    const conversation = await createConversation();
    const text = envelope('请确认午饭。', { toolCall: { name: 'transaction.create', arguments: {
      type: 'expense', amountCents: 2500, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', date: '2026-09-20', note: 'lunch',
    } } });
    turns.push({ kind: 'native-responses', value: { ...nativeOutput(text), [field]: field === 'error'
      ? { code: 'server_error', message: 'PRIVATE_FINAL_ERROR' } : { reason: 'max_output_tokens' } } });
    const created = await createGeneration(conversation, { version: 1, clientRequestId: `native-conflict-${field}`, input: { type: 'text', text: '午饭 25 元' } });
    const finished = await waitForTerminal(conversation, created.generation!.id);
    expect(finished.status).toBe('failed'); expect(finished.messages).toHaveLength(0);
    expect(JSON.stringify(finished.error)).not.toContain('PRIVATE_');
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    expect(providerBodies).toHaveLength(1);
  });
});

describe('generation creation contract', () => {
  it('requires authentication and the CSRF header', async () => {
    const anonymous = await app.inject({
      method: 'GET',
      url: '/api/v1/assistant/conversations/whatever/generations',
      headers: CSRF,
    });
    expect(anonymous.statusCode).toBe(401);

    const noCsrf = await app.inject({
      method: 'POST',
      url: '/api/v1/assistant/conversations/whatever/generations',
      headers: { Cookie: `${SESSION_COOKIE}=${cookie}` },
      payload: { version: 1, clientRequestId: 'req_1', input: { type: 'text', text: 'hi' } },
    });
    expect(noCsrf.statusCode).toBe(403);
  });

  it('rejects unknown fields, wrong version and bad input shapes', async () => {
    const conversationId = await createConversation();
    const unknownField = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_unknown',
      input: { type: 'text', text: 'hello' },
      extra: true,
    });
    expect(unknownField.statusCode).toBe(400);
    expect(unknownField.error?.code).toBe('ASSISTANT_GENERATION_INVALID');

    const badVersion = await createGeneration(conversationId, {
      version: 2,
      clientRequestId: 'req_version',
      input: { type: 'text', text: 'hello' },
    });
    expect(badVersion.statusCode).toBe(400);

    const badInput = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_input',
      input: { type: 'text', text: '   ' },
    });
    expect(badInput.statusCode).toBe(400);
    expect(turns.length).toBe(0);
  });

  it('replays an identical payload with 200 and rejects a conflicting one with 409', async () => {
    const conversationId = await createConversation();
    turns.push(bufferedEnvelope({ message: 'ok', toolCall: null, clarification: null }));
    const body = { version: 1, clientRequestId: 'req_replay', input: { type: 'text', text: '你好' } };
    const first = await createGeneration(conversationId, body);
    expect(first.statusCode).toBe(202);
    expect(first.created).toBe(true);
    await waitForTerminal(conversationId, first.generation!.id);

    const replay = await createGeneration(conversationId, body);
    expect(replay.statusCode).toBe(200);
    expect(replay.created).toBe(false);
    expect(replay.generation?.id).toBe(first.generation?.id);

    const conflict = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_replay',
      input: { type: 'text', text: '不同内容' },
    });
    expect(conflict.statusCode).toBe(409);
    expect(conflict.error?.code).toBe('ASSISTANT_REQUEST_CONFLICT');
    // A conflict and a replay must not have produced extra provider work.
    expect(providerBodies.length).toBe(1);
  });

  it('rejects a second generation while one is live, from both new and legacy entry points', async () => {
    const conversationId = await createConversation();
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    turns.push({ kind: 'sse', chunks: sseEnvelope('仍然在生成'), gate });
    const first = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_active',
      input: { type: 'text', text: '统计一下' },
    });
    expect(first.statusCode).toBe(202);
    await waitForStatus(conversationId, first.generation!.id, 'running');

    const second = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_active_2',
      input: { type: 'text', text: '再来一次' },
    });
    expect(second.statusCode).toBe(409);
    expect(second.error?.code).toBe('ASSISTANT_GENERATION_ACTIVE');

    const legacy = await inject('POST', `/api/v1/assistant/conversations/${conversationId}/messages`, {
      text: '旧入口',
      clientRequestId: 'legacy_req_1',
    });
    expect(legacy.statusCode).toBe(409);
    expect((legacy.json() as { error: { code: string } }).error.code).toBe('ASSISTANT_GENERATION_ACTIVE');

    release();
    const finished = await waitForTerminal(conversationId, first.generation!.id);
    expect(finished.status).toBe('completed');
    // Neither rejected attempt produced its own generation row.
    const rows = db
      .prepare('SELECT COUNT(*) AS c FROM assistant_generations WHERE conversation_id = ?')
      .get(conversationId) as { c: number };
    expect(rows.c).toBe(1);
  });
});

describe('streamed generation lifecycle', () => {
  it('delivers ordered events, a stable message id and the captured server today', async () => {
    const conversationId = await createConversation();
    turns.push({ kind: 'sse', chunks: sseEnvelope('今天几号？今天是 2026-09-22。') });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_stream',
      input: { type: 'text', text: '今天几号' },
    });
    expect(created.statusCode).toBe(202);
    expect(created.generation?.delivery).toBe('stream');

    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('answer');
    expect(finished.messageIds.length).toBe(1);
    expect((finished.messages[0] as { content: { generationId: string } }).content.generationId).toBe(created.generation!.id);

    const events = await inject(
      'GET',
      `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/events?afterSeq=0`,
    );
    const raw = events.body;
    expect(raw).toContain('id: 1');
    expect(raw).toContain('event: state');
    expect(raw).toContain('event: text-delta');
    expect(raw).toContain('event: message');
    expect(raw).toContain('event: terminal');
    // Replay is not a new model call.
    expect(providerBodies.length).toBe(1);
    // The captured server date is in the prompt, not the device's.
    const body = providerBodies[0] as { messages: { content: string }[] };
    const prompt = body.messages.map((message) => message.content).join('\n');
    expect(prompt).toContain('2026-09-22');
    expect(prompt).toContain('serverToday');
  });

  it('rejects a replay request beyond lastSeq before any model work', async () => {
    const conversationId = await createConversation();
    turns.push({ kind: 'sse', chunks: sseEnvelope('ok') });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_replay_gap',
      input: { type: 'text', text: '你好' },
    });
    await waitForTerminal(conversationId, created.generation!.id);

    const gap = await inject(
      'GET',
      `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/events?afterSeq=999`,
    );
    expect(gap.statusCode).toBe(409);
    expect((gap.json() as { error: { code: string } }).error.code).toBe('ASSISTANT_REPLAY_UNAVAILABLE');

    const negative = await inject(
      'GET',
      `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/events?afterSeq=-1`,
    );
    expect(negative.statusCode).toBe(400);
    expect(providerBodies.length).toBe(1);
  });

  it('exposes the latest generation without starting model work', async () => {
    const conversationId = await createConversation();
    turns.push({ kind: 'sse', chunks: sseEnvelope('hello') });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_latest',
      input: { type: 'text', text: 'hi' },
    });
    await waitForTerminal(conversationId, created.generation!.id);

    const latest = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations?limit=1`);
    expect(latest.statusCode).toBe(200);
    const items = (latest.json() as { items: AssistantGenerationSnapshot[] }).items;
    expect(items.length).toBe(1);
    expect(items[0]!.id).toBe(created.generation!.id);
    expect(providerBodies.length).toBe(1);

    const badLimit = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations?limit=5`);
    expect(badLimit.statusCode).toBe(400);
  });

  it('fails explicitly on a malformed stream instead of emitting a fake reply', async () => {
    const conversationId = await createConversation();
    turns.push({
      kind: 'sse',
      chunks: [deltaFrame('{"message":"truncated'), deltaFrame('', 'stop'), 'data: [DONE]\n\n'],
    });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_bad_stream',
      input: { type: 'text', text: 'hi' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('failed');
    expect(finished.outcome).toBeNull();
    expect(finished.messages.length).toBe(0);
    expect(finished.error?.code).toBe('ASSISTANT_STREAM_BOUNDS');
  });

  it('fails when the provider answers with a non-stream content type', async () => {
    const conversationId = await createConversation();
    turns.push({ kind: 'sse', chunks: sseEnvelope('ignored'), contentType: 'application/json' });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_ct',
      input: { type: 'text', text: 'hi' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('failed');
  });

  it('keeps responses/custom modes explicitly buffered', async () => {
    const conversationId = await createConversation();
    new AiConfigService(db, { aiEncryptionKey: KEY, production: false, now: () => currentNow }).save({
      enabled: true,
      mode: 'responses',
      name: 'buffered provider',
      url: 'https://provider.example.test/v1/responses',
      method: 'POST',
      model: 'test-model',
      timeoutMs: 5_000,
      headers: {},
      auth: { kind: 'bearer' },
      bodyTemplate: null,
      responsePath: 'choices[0].message.content',
      secret: 'test-only-provider-secret',
    });
    let release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    turns.push({ kind: 'gated-envelope', gate, value: { message: '完整回复模式', toolCall: null, clarification: null } });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_buffered',
      input: { type: 'text', text: 'hi' },
    });
    try {
      expect(created.generation?.delivery).toBe('buffered');
      await waitFor(async () => providerBodies.length ? true : null);
      const live = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/trace`);
      expect(live.json()).toMatchObject({ generationStatus: 'running', items: [{ kind: 'thinking', status: 'running' }] });
    } finally { release(); }
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.messages.length).toBe(1);
  });

  it('cancels explicitly and is idempotent, without touching the ledger', async () => {
    const conversationId = await createConversation();
    const ledgerBefore = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    // A gated turn keeps the generation live until Stop arrives, and `head` has already
    // delivered one partial delta the snapshot must expose.
    turns.push({
      kind: 'sse',
      head: [deltaFrame('{"message":"半')],
      chunks: sseEnvelope('半途而废'),
      gate,
    });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_cancel',
      input: { type: 'text', text: '统计' },
    });
    await waitForStatus(conversationId, created.generation!.id, 'running');

    // The provisional text is visible before the upstream turn completes...
    const partial = await waitFor(
      async () => {
        const response = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}`);
        const candidate = (response.json() as { generation: AssistantGenerationSnapshot }).generation.partialMessages[0];
        return candidate !== undefined && candidate.text.length > 0 ? candidate : null;
      },
    );
    expect(partial.text.length).toBeGreaterThan(0);
    expect(partial.validated).toBe(false);

    const cancelled = await inject(
      'POST',
      `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/cancel`,
    );
    expect(cancelled.statusCode).toBe(200);
    const snapshot = (cancelled.json() as { generation: AssistantGenerationSnapshot }).generation;
    expect(snapshot.status).toBe('cancelled');
    expect(snapshot.outcome).toBeNull();

    const again = await inject(
      'POST',
      `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/cancel`,
    );
    expect(again.statusCode).toBe(200);
    expect((again.json() as { generation: AssistantGenerationSnapshot }).generation.status).toBe('cancelled');
    release();
    const trace = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/trace`);
    expect(trace.json()).toMatchObject({
      generationStatus: 'cancelled',
      items: [{ kind: 'thinking', status: 'failed', finishedAt: currentNow }],
    });
    const ledgerAfter = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    expect(ledgerAfter).toBe(ledgerBefore);
    // A cancelled generation never grows a result message.
    expect((await waitForTerminal(conversationId, created.generation!.id)).messages.length).toBe(0);
  });
});

describe('clarification choices', () => {
  async function awaitChoice(): Promise<{ conversationId: string; generationId: string; questionId: string; options: { id: string; label: string }[] }> {
    const conversationId = await createConversation();
    turns.push({
      kind: 'sse',
      chunks: sseEnvelope('请选择付款账户', {
        clarification: { question: '使用哪个账户？', options: ['微信', '银行卡'] },
      }),
    });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: `req_choice_${Math.random().toString(36).slice(2)}`,
      input: { type: 'text', text: '午饭用哪个账户' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('awaiting-choice');
    const message = finished.messages[0] as {
      content: { clarification: { id: string; selection: string; options: { id: string; label: string }[]; allowFreeText: boolean } };
    };
    expect(message.content.clarification.selection).toBe('single');
    expect(message.content.clarification.allowFreeText).toBe(true);
    expect(message.content.clarification.options.length).toBe(2);
    return {
      conversationId,
      generationId: created.generation!.id,
      questionId: message.content.clarification.id,
      options: message.content.clarification.options,
    };
  }

  it('accepts a single-select answer, consumes the question and continues the conversation', async () => {
    const choice = await awaitChoice();
    const option = choice.options[0]!;
    turns.push({ kind: 'sse', chunks: sseEnvelope('好的，已记录为微信。') });
    const next = await createGeneration(choice.conversationId, {
      version: 1,
      clientRequestId: 'req_choice_answer',
      input: {
        type: 'choice',
        sourceGenerationId: choice.generationId,
        questionId: choice.questionId,
        optionId: option.id,
      },
    });
    expect(next.statusCode).toBe(202);
    const finished = await waitForTerminal(choice.conversationId, next.generation!.id);
    expect(finished.status).toBe('completed');
    const userMessage = finished.userMessage as { content: { text: string } };
    expect(userMessage.content.text).toBe(option.label);

    // Replaying the same question is now stale, even with a fresh request id.
    const stale = await createGeneration(choice.conversationId, {
      version: 1,
      clientRequestId: 'req_choice_stale',
      input: {
        type: 'choice',
        sourceGenerationId: choice.generationId,
        questionId: choice.questionId,
        optionId: choice.options[1]!.id,
      },
    });
    expect(stale.statusCode).toBe(409);
    expect(stale.error?.code).toBe('ASSISTANT_CHOICE_STALE');
  });

  it('rejects a forged option id and a wrong question id', async () => {
    const choice = await awaitChoice();
    const forged = await createGeneration(choice.conversationId, {
      version: 1,
      clientRequestId: 'req_forged',
      input: {
        type: 'choice',
        sourceGenerationId: choice.generationId,
        questionId: choice.questionId,
        optionId: 'forged-option',
      },
    });
    expect(forged.statusCode).toBe(409);
    expect(forged.error?.code).toBe('ASSISTANT_CHOICE_STALE');

    const wrongQuestion = await createGeneration(choice.conversationId, {
      version: 1,
      clientRequestId: 'req_wrong_question',
      input: {
        type: 'choice',
        sourceGenerationId: choice.generationId,
        questionId: 'not-the-question',
        optionId: choice.options[0]!.id,
      },
    });
    expect(wrongQuestion.statusCode).toBe(409);
  });

  it('accepts a free-text answer and supersedes the question', async () => {
    const choice = await awaitChoice();
    turns.push({ kind: 'sse', chunks: sseEnvelope('收到你的补充。') });
    const next = await createGeneration(choice.conversationId, {
      version: 1,
      clientRequestId: 'req_choice_text',
      input: {
        type: 'choice-text',
        sourceGenerationId: choice.generationId,
        questionId: choice.questionId,
        text: '用现金吧',
      },
    });
    expect(next.statusCode).toBe(202);
    const finished = await waitForTerminal(choice.conversationId, next.generation!.id);
    expect((finished.userMessage as { content: { text: string } }).content.text).toBe('用现金吧');
  });

  it('rejects a choice from another conversation', async () => {
    const choice = await awaitChoice();
    const other = await createConversation();
    const stolen = await createGeneration(other, {
      version: 1,
      clientRequestId: 'req_cross_conversation',
      input: {
        type: 'choice',
        sourceGenerationId: choice.generationId,
        questionId: choice.questionId,
        optionId: choice.options[0]!.id,
      },
    });
    expect(stolen.statusCode).toBe(409);
    expect(stolen.error?.code).toBe('ASSISTANT_CHOICE_STALE');
  });

  it('supersedes a live question when the user sends ordinary text instead', async () => {
    const choice = await awaitChoice();
    turns.push({ kind: 'sse', chunks: sseEnvelope('好，按你说的来。') });
    const superseded = await createGeneration(choice.conversationId, {
      version: 1,
      clientRequestId: 'req_supersede_text',
      input: { type: 'text', text: '算了，用现金' },
    });
    expect(superseded.statusCode).toBe(202);
    await waitForTerminal(choice.conversationId, superseded.generation!.id);

    const lateClick = await createGeneration(choice.conversationId, {
      version: 1,
      clientRequestId: 'req_after_supersede',
      input: {
        type: 'choice',
        sourceGenerationId: choice.generationId,
        questionId: choice.questionId,
        optionId: choice.options[1]!.id,
      },
    });
    expect(lateClick.statusCode).toBe(409);
    expect(lateClick.error?.code).toBe('ASSISTANT_CHOICE_STALE');
  });

  it('treats a write-tool turn as a pending confirmation, never as a booking', async () => {
    const conversationId = await createConversation();
    const ledgerBefore = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    turns.push({
      kind: 'sse',
      chunks: sseEnvelope('请确认这笔支出。', {
        toolCall: {
          name: 'transaction.create',
          arguments: {
            type: 'expense',
            amountCents: 2500,
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            date: '2026-09-20',
            note: '午饭',
          },
        },
      }),
    });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_write',
      input: { type: 'text', text: '午饭 25 元' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('pending-confirmation');
    const ledgerAfter = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    expect(ledgerAfter).toBe(ledgerBefore);
    const card = (finished.messages[0] as { content: { card?: { status: string; writes: boolean } } }).content.card;
    expect(card?.status).toBe('pending');
    expect(card?.writes).toBe(true);
  });

  it('keeps the write card stable when the step announced a provisional bubble id', async () => {
    const conversationId = await createConversation();
    turns.push({
      kind: 'sse',
      chunks: sseEnvelope('请确认这笔支出。', {
        toolCall: {
          name: 'transaction.create',
          arguments: {
            type: 'expense',
            amountCents: 2500,
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            date: '2026-09-20',
            note: '午饭',
          },
        },
      }),
    });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_write_stable_partial',
      input: { type: 'text', text: '午饭 25 元' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('pending-confirmation');
    // The card replaces the step's provisional bubble instead of adding a second one.
    const deltaIds = db
      .prepare("SELECT json_extract(payload_json, '$.messageId') AS id, MIN(seq) AS first FROM assistant_generation_events WHERE generation_id = ? AND type = 'text-delta' GROUP BY id ORDER BY first")
      .all(created.generation!.id) as { id: string; first: number }[];
    expect(deltaIds.length).toBe(1);
    expect(finished.messageIds).toEqual([deltaIds[0]!.id]);
    expect(finished.partialMessages).toEqual([]);
    expect(
      (db.prepare("SELECT COUNT(*) AS c FROM assistant_generation_events WHERE generation_id = ? AND type = 'message'").get(created.generation!.id) as { c: number }).c,
    ).toBe(1);
    // The card points at the pending action that was persisted with it.
    const pending = db
      .prepare('SELECT id FROM assistant_pending_actions WHERE conversation_id = ?')
      .get(conversationId) as { id: string };
    expect((finished.messages[0] as { content: { card?: { actionId: string } } }).content.card?.actionId).toBe(pending.id);
  });

  it('rejects a clarification that coexists with a tool call', async () => {
    const conversationId = await createConversation();
    turns.push(
      { kind: 'sse', chunks: sseEnvelope('both', { toolCall: { name: 'stats.monthly', arguments: {} }, clarification: { question: 'q', options: ['a', 'b'] } }) },
    );
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_both',
      input: { type: 'text', text: 'hi' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('failed');
  });
});

describe('live SSE over a real connection', () => {
  it.each(['chat-completions', 'responses'] as const)('delivers %s first text before the upstream turn completes, then the terminal frame', async (mode) => {
    if (mode === 'responses') new AiConfigService(db, { aiEncryptionKey: KEY, production: false, now: () => currentNow }).save({
      mode, url: 'https://provider.example.test/v1/responses', responsePath: 'output_text',
    });
    await app.listen({ host: '127.0.0.1', port: 0 });
    const address = app.server.address();
    if (address === null || typeof address === 'string') throw new Error('no listening port');
    const base = `http://127.0.0.1:${address.port}`;

    const login = await fetch(`${base}/api/v1/auth/login`, {
      method: 'POST',
      headers: { ...CSRF, 'content-type': 'application/json' },
      body: JSON.stringify({ username: USERNAME, password: PASSWORD }),
    });
    const session = String(login.headers.get('set-cookie')).split(';')[0] ?? '';
    const headers = { ...CSRF, Cookie: session };
    const conversation = (await (
      await fetch(`${base}/api/v1/assistant/conversations`, {
        method: 'POST',
        headers: { ...headers, 'content-type': 'application/json' },
        body: JSON.stringify({ title: 'sse' }),
      })
    ).json()) as { id: string };

    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    turns.push(mode === 'responses' ? gatedNative('先到的一段全篇结束', '先到的一段', gate) : {
      kind: 'sse',
      // The first decoded characters precede the controlled completion gate.
      head: [deltaFrame('{"message":"'), deltaFrame('先到的一段')],
      chunks: [
        deltaFrame('全篇结束'),
        deltaFrame('","toolCall":null,"clarification":null}'),
        deltaFrame('', 'stop'),
        'data: [DONE]\n\n',
      ],
      gate,
    });
    const created = (await (
      await fetch(`${base}/api/v1/assistant/conversations/${conversation.id}/generations`, {
        method: 'POST',
        headers: { ...headers, 'content-type': 'application/json' },
        body: JSON.stringify({ version: 1, clientRequestId: 'req_live_sse', input: { type: 'text', text: 'hi' } }),
      })
    ).json()) as { generation: AssistantGenerationSnapshot };

    const stream = await fetch(
      `${base}/api/v1/assistant/conversations/${conversation.id}/generations/${created.generation.id}/events?afterSeq=0`,
      { headers },
    );
    expect(stream.headers.get('content-type')).toContain('text/event-stream');
    const reader = stream.body!.getReader();
    const decoder = new TextDecoder();
    let received = '';
    // A single in-flight read is kept across polls. Racing a fresh `reader.read()` against
    // a timer and then treating the timer placeholder as `done` would abort the wait after
    // one tick, so an event that legitimately arrives a little later looks like EOF.
    let pendingRead: Promise<Awaited<ReturnType<typeof reader.read>>> | null = null;
    const readUntil = async (needle: string, timeoutMs: number): Promise<boolean> => {
      const deadline = Date.now() + timeoutMs;
      while (Date.now() < deadline && !received.includes(needle)) {
        pendingRead ??= reader.read();
        const read = await Promise.race([
          pendingRead,
          new Promise<null>((resolve) => setTimeout(() => resolve(null), 25)),
        ]);
        if (read === null) continue;
        pendingRead = null;
        if (read.value !== undefined) received += decoder.decode(read.value, { stream: true });
        if (read.done) break;
      }
      return received.includes(needle);
    };

    // The partial text must arrive while the provider turn is still open (the gate is
    // unresolved), which is exactly what "real streaming, not simulated typing" means.
    try {
      expect(await readUntil('event: text-delta', 3_000)).toBe(true);
      expect(received).not.toContain('event: terminal');
      expect(received).not.toContain('INTERMEDIATE_PROVIDER_COMMENTARY');
      release();
      for (let attempt = 0; attempt < 400; attempt += 1) {
        const snapshot = (await (
          await fetch(`${base}/api/v1/assistant/conversations/${conversation.id}/generations/${created.generation.id}`, { headers })
        ).json()) as { generation: AssistantGenerationSnapshot };
        if (['completed', 'failed', 'cancelled', 'interrupted'].includes(snapshot.generation.status)) break;
        await new Promise((resolve) => setTimeout(resolve, 5));
      }
      expect(await readUntil('event: terminal', 3_000)).toBe(true);
      expect(received).toContain('全篇结束');
      expect(received).toContain('"status":"completed"');
    } finally { release(); await reader.cancel().catch(() => undefined); }
  });
});

describe('archival and restart recovery', () => {
  it('fences a live generation when its conversation is archived, with no late message', async () => {
    const conversationId = await createConversation();
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    turns.push({ kind: 'sse', chunks: sseEnvelope('迟到的回复'), gate });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_archive',
      input: { type: 'text', text: 'hi' },
    });
    await waitForStatus(conversationId, created.generation!.id, 'running');

    await waitFor(async () => providerBodies.length ? true : null);
    const archived = await inject('DELETE', `/api/v1/assistant/conversations/${conversationId}`);
    expect(archived.statusCode).toBe(200);
    const row = db
      .prepare('SELECT status, outcome FROM assistant_generations WHERE id = ?')
      .get(created.generation!.id) as { status: string; outcome: string | null };
    expect(row.status).toBe('interrupted');
    expect(row.outcome).toBeNull();
    expect(db.prepare('SELECT status FROM assistant_generation_trace WHERE generation_id=?')
      .all(created.generation!.id)).toEqual([{ status: 'failed' }]);

    // Late provider output must not resurrect the generation or persist a message.
    release();
    await new Promise((resolve) => setTimeout(resolve, 50));
    const after = db
      .prepare('SELECT status FROM assistant_generations WHERE id = ?')
      .get(created.generation!.id) as { status: string };
    expect(after.status).toBe('interrupted');
    const messageCount = db
      .prepare("SELECT COUNT(*) AS c FROM assistant_messages WHERE conversation_id = ? AND role = 'assistant'")
      .get(conversationId) as { c: number };
    expect(messageCount.c).toBe(0);
  });

  it('recovers unfinished generations as interrupted on boot without calling the provider', async () => {
    const conversationId = await createConversation();
    turns.push({ kind: 'sse', chunks: sseEnvelope('never used') });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_recover',
      input: { type: 'text', text: 'hi' },
    });
    await waitForTerminal(conversationId, created.generation!.id);

    // Simulate a crash mid-generation: force the row back to running, then boot again.
    db.prepare("UPDATE assistant_generations SET status = 'running', outcome = NULL WHERE id = ?")
      .run(created.generation!.id);
    db.prepare(`INSERT INTO assistant_generation_trace
      (id, generation_id, conversation_id, step, kind, status, started_at, created_at)
      VALUES ('unfinished-tool', ?, ?, 2, 'tool', 'running', ?, ?)`)
      .run(created.generation!.id, conversationId, NOW, NOW);
    const before = providerBodies.length;
    const second = buildApp({
      config: loadConfig({
        NODE_ENV: 'test',
        LOG_LEVEL: 'silent',
        JIZHANG_USERNAME: USERNAME,
        JIZHANG_PASSWORD_HASH: 'unused',
        JIZHANG_AI_ENCRYPTION_KEY: KEY,
        DATA_DIR: testDataDir,
      }),
      db,
      secureCookies: false,
      now: () => currentNow,
      fetchImpl: streamingFetch,
      generationDelayMs: 0,
      generationStepDelayMs: 0,
    });
    // Recovery runs while the plugin tree is being built, not in `buildApp` itself.
    await second.ready();
    const recovered = db
      .prepare('SELECT status, error_code FROM assistant_generations WHERE id = ?')
      .get(created.generation!.id) as { status: string; error_code: string | null };
    expect(recovered.status).toBe('interrupted');
    expect(recovered.error_code).toBe('ASSISTANT_GENERATION_INTERRUPTED');
    expect(providerBodies.length).toBe(before);
    expect(db.prepare("SELECT status, finished_at FROM assistant_generation_trace WHERE id='unfinished-tool'").get())
      .toMatchObject({ status: 'failed', finished_at: currentNow });
    await second.close();
  });
});

describe('emoji boundaries in streamed deltas', () => {
  it('keeps offsets contiguous and never emits half of a surrogate pair', async () => {
    const conversationId = await createConversation();
    // Fills the 4000-unit display budget exactly and ends on a surrogate pair, so the
    // coalescing/offset arithmetic is exercised right at the boundary.
    const answer = '字'.repeat(3_998) + '👍';
    turns.push({ kind: 'sse', chunks: sseEnvelope(answer) });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_emoji_budget',
      input: { type: 'text', text: '长回复' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    const deltas = db
      .prepare("SELECT json_extract(payload_json, '$.text') AS text, json_extract(payload_json, '$.offset') AS offset, json_extract(payload_json, '$.messageId') AS messageId FROM assistant_generation_events WHERE generation_id = ? AND type = 'text-delta' ORDER BY seq")
      .all(created.generation!.id) as { text: string; offset: number; messageId: string }[];
    expect(deltas.length).toBeGreaterThan(0);
    let expectedOffset = 0;
    for (const delta of deltas) {
      expect(delta.offset).toBe(expectedOffset);
      expect(delta.messageId).toBe(finished.messageIds[0]);
      expectedOffset += delta.text.length;
      // No unpaired surrogate anywhere in the emitted text.
      for (let index = 0; index < delta.text.length; index += 1) {
        const code = delta.text.charCodeAt(index);
        if (code >= 0xd800 && code <= 0xdbff) {
          const next = delta.text.charCodeAt(index + 1);
          expect(code >= 0xd800 && code <= 0xdbff && next >= 0xdc00 && next <= 0xdfff).toBe(true);
        }
        expect(code >= 0xdc00 && code <= 0xdfff && index === 0 && !(delta.text.charCodeAt(-1) >= 0xd800)).toBe(false);
      }
    }
    // The whole displayed answer arrived, and never more than the per-turn budget.
    expect(expectedOffset).toBe(answer.length);
    expect(expectedOffset).toBeLessThanOrEqual(4_000);
    expect((finished.messages[0] as { content: { text: string } }).content.text.endsWith('👍')).toBe(true);
  });
});

describe('buffered provider Unicode boundary', () => {
  it('never persists a lone surrogate when the buffered message ends on an emoji', async () => {
    const conversationId = await createConversation();
    // Buffered delivery (responses/custom) has no tokenizer ceiling, so the raw provider
    // string is the one that reaches the final `message` event and the durable row.
    new AiConfigService(db, { aiEncryptionKey: KEY, production: false, now: () => currentNow }).save({
      enabled: true,
      mode: 'responses',
      name: 'buffered provider',
      url: 'https://provider.example.test/v1/responses',
      method: 'POST',
      model: 'test-model',
      timeoutMs: 5_000,
      headers: {},
      auth: { kind: 'bearer' },
      bodyTemplate: null,
      responsePath: 'choices[0].message.content',
      secret: 'test-only-provider-secret',
    });
    turns.push(bufferedEnvelope({ message: '字'.repeat(3_999) + '😀', toolCall: null, clarification: null }));
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_buffered_emoji_boundary',
      input: { type: 'text', text: '长回复' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    const text = (finished.messages[0] as { content: { text: string } }).content.text;
    // The 4000-unit budget was not silently widened to keep the emoji: it was dropped as a
    // whole character instead of persisting half of it.
    expect(text.length).toBe(3_999);
    for (let index = 0; index < text.length; index += 1) {
      const code = text.charCodeAt(index);
      expect(code >= 0xd800 && code <= 0xdbff).toBe(false);
      expect(code >= 0xdc00 && code <= 0xdfff).toBe(false);
    }
    // The same safe text is what the durable row and the `message` event carry.
    const row = db
      .prepare("SELECT content_json FROM assistant_messages WHERE conversation_id = ? AND role = 'assistant'")
      .get(conversationId) as { content_json: string };
    expect(JSON.parse(row.content_json).text).toBe(text);
  });
});

describe('unexpected loop failures', () => {
  it('still writes a terminal status instead of leaving the generation running', async () => {
    const conversationId = await createConversation();
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    turns.push({ kind: 'sse', chunks: sseEnvelope('半途'), gate });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_loop_throw',
      input: { type: 'text', text: '统计' },
    });
    await waitForStatus(conversationId, created.generation!.id, 'running');
    // Corrupt the provisional snapshot mid-run so an internal parse failure escapes the
    // step loop: the run wrapper must still land a terminal row, never a stuck `running`.
    db.prepare("UPDATE assistant_generations SET partials_json = 'not-json' WHERE id = ?").run(created.generation!.id);
    release();
    // Read the row directly: a corrupt snapshot cannot be read through the API, which is
    // exactly why the status transition itself must still happen.
    let status = '';
    for (let attempt = 0; attempt < 400; attempt += 1) {
      status = (db.prepare('SELECT status FROM assistant_generations WHERE id = ?').get(created.generation!.id) as { status: string }).status;
      if (['completed', 'failed', 'cancelled', 'interrupted'].includes(status)) break;
      await new Promise((resolve) => setTimeout(resolve, 5));
    }
    expect(status).toBe('failed');
    const terminal = db
      .prepare("SELECT COUNT(*) AS c FROM assistant_generation_events WHERE generation_id = ? AND type = 'terminal'")
      .get(created.generation!.id) as { c: number };
    expect(terminal.c).toBe(1);
  });
});

describe('legacy and v1 mutual exclusion', () => {
  it('refuses a new generation while a legacy provider turn is in flight', async () => {
    const conversationId = await createConversation();
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    turns.push({ kind: 'gated-envelope', value: { message: '旧入口回复', toolCall: null, clarification: null }, gate });

    const legacy = Promise.resolve(inject('POST', `/api/v1/assistant/conversations/${conversationId}/messages`, {
      text: '旧入口问题',
      clientRequestId: 'legacy_blocking_1',
    }));
    // The orchestrator persists a `running` progress bubble before it calls the provider,
    // which is proof the legacy turn already holds the exclusion.
    await waitFor(async () => {
      const response = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/messages`);
      const items = (response.json() as { items: { content: { progress?: { state: string } } }[] }).items;
      return items.some((message) => message.content.progress?.state === 'running') ? true : null;
    });
    const blocked = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_during_legacy',
      input: { type: 'text', text: '新入口问题' },
    });
    expect(blocked.statusCode).toBe(409);
    expect(blocked.error?.code).toBe('ASSISTANT_GENERATION_ACTIVE');

    release();
    const legacyResponse = await legacy;
    expect(legacyResponse.statusCode).toBe(200);

    // Once the legacy turn finished the v1 entry point is open again.
    turns.push({ kind: 'sse', chunks: sseEnvelope('可以了') });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_after_legacy',
      input: { type: 'text', text: '现在可以了吗' },
    });
    expect(created.statusCode).toBe(202);
    expect((await waitForTerminal(conversationId, created.generation!.id)).status).toBe('completed');
  });
});

describe('streamed tool steps, wrong-conversation cancel and dedup', () => {
  it('persists read-tool narration under its own provisional bubble id', async () => {
    const conversationId = await createConversation();
    // A read tool buys an extra closed set: the narration of step 0 must be durable (the
    // client can already see it) and must reuse the bubble id announced for *that* step.
    turns.push({ kind: 'sse', chunks: sseEnvelope('我先查一下最近的账单。', { toolCall: { name: 'transactions.recent', arguments: { limit: 5 } } }) });
    turns.push({ kind: 'sse', chunks: sseEnvelope('最近没有新的账单。') });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_tool_narration',
      input: { type: 'text', text: '最近有什么账单' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('answer');
    const trace = await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}/trace`);
    expect(trace.json().items).toMatchObject([
      { kind: 'thinking', status: 'ok' }, { kind: 'tool', status: 'ok', toolName: 'transactions.recent' },
      { kind: 'thinking', status: 'ok' }, { kind: 'result', status: 'ok' },
    ]);
    // Each successful read is durable before the next provider decision. Its separate
    // result card survives later failures and is available in subsequent prompt history.
    expect(finished.messageIds.length).toBe(3);
    expect((finished.messages[0] as { kind: string }).kind).toBe('text');
    expect((finished.messages[0] as { content: { text: string } }).content.text).toBe('我先查一下最近的账单。');
    expect((finished.messages[1] as { kind: string }).kind).toBe('result');
    expect((finished.messages[2] as { kind: string }).kind).toBe('text');
    // The narration was persisted under the id the step announced, not an orphan one.
    const deltaIds = db
      .prepare("SELECT json_extract(payload_json, '$.messageId') AS id, MIN(seq) AS first FROM assistant_generation_events WHERE generation_id = ? AND type = 'text-delta' GROUP BY id ORDER BY first")
      .all(created.generation!.id) as { id: string; first: number }[];
    expect(deltaIds.map((row) => row.id)).toEqual([finished.messageIds[0], finished.messageIds[2]]);
    // Each bubble has exactly one `message` event and no lingering provisional snapshot.
    const messageEvents = db
      .prepare("SELECT COUNT(*) AS c FROM assistant_generation_events WHERE generation_id = ? AND type = 'message'")
      .get(created.generation!.id) as { c: number };
    expect(messageEvents.c).toBe(3);
    expect(finished.partialMessages).toEqual([]);
    expect(providerBodies.length).toBe(2);
  });

  it('refuses a cancel addressed through the wrong conversation without aborting it', async () => {
    const conversationId = await createConversation();
    const otherConversationId = await createConversation();
    let release: () => void = () => undefined;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    turns.push({ kind: 'sse', chunks: sseEnvelope('还在生成'), gate });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_wrong_conv_cancel',
      input: { type: 'text', text: '统计' },
    });
    await waitForStatus(conversationId, created.generation!.id, 'running');

    const wrong = await inject(
      'POST',
      `/api/v1/assistant/conversations/${otherConversationId}/generations/${created.generation!.id}/cancel`,
    );
    expect(wrong.statusCode).toBe(404);
    expect((wrong.json() as { error: { code: string } }).error.code).toBe('ASSISTANT_GENERATION_NOT_FOUND');
    // Ownership is enforced *before* anything is aborted: the real generation still runs.
    expect((await inject('GET', `/api/v1/assistant/conversations/${conversationId}/generations/${created.generation!.id}`)).json())
      .toMatchObject({ generation: { status: 'running' } });

    release();
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('completed');
  });

  it('fails a generation whose streamed tool call is invalid, with no message persisted', async () => {
    const conversationId = await createConversation();
    turns.push({
      kind: 'sse',
      chunks: sseEnvelope('我准备记录这笔支出。', {
        toolCall: { name: 'transaction.create', arguments: { type: 'expense' } },
      }),
    });
    const created = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'req_invalid_tool',
      input: { type: 'text', text: '午饭 25' },
    });
    const finished = await waitForTerminal(conversationId, created.generation!.id);
    expect(finished.status).toBe('failed');
    expect(finished.outcome).toBeNull();
    expect(finished.messageIds).toEqual([]);
    expect(finished.error?.code).toBe('ASSISTANT_STREAM_BOUNDS');
    const assistantCount = db
      .prepare("SELECT COUNT(*) AS c FROM assistant_messages WHERE conversation_id = ? AND role = 'assistant'")
      .get(conversationId) as { c: number };
    expect(assistantCount.c).toBe(0);
  });
});

describe('legacy exclusion cleanup', () => {
  it('does not leave the conversation busy after invalid attachment validation', async () => {
    const id = await createConversation();
    const invalid = await inject('POST', `/api/v1/assistant/conversations/${id}/messages`, {
      text: 'test', attachment: { fileName: 'invalid.pdf', fileBase64: 'aGVsbG8=' },
    });
    expect(invalid.statusCode).toBe(400);
    turns.push({ kind: 'sse', chunks: sseEnvelope('ready') });
    const next = await createGeneration(id, {
      version: 1, clientRequestId: 'after-invalid-attachment', input: { type: 'text', text: 'hello' },
    });
    expect(next.statusCode).toBe(202);
    expect((await waitForTerminal(id, next.generation!.id)).status).toBe('completed');
  });
});

describe('background history organization', () => {
  it('keeps the analysis alive after answering a date clarification', async () => {
    db.prepare(`INSERT INTO transactions
      (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
      VALUES ('history-bill',0,100,'builtin-expense-food','builtin-default-account',?,'','[]',0,0,?)`).run(NOW, NOW);
    const conversation = await createConversation();
    turns.push({ kind: 'sse', chunks: sseEnvelope('请选择范围', {
      clarification: { question: '选择日期范围', options: ['本月', '上月'] },
    }) });
    const first = await createGeneration(conversation, {
      version: 1, clientRequestId: 'history-question', input: { type: 'text', text: '整理历史账单' },
    });
    const question = clarificationOf(await waitForTerminal(conversation, first.generation!.id));
    let release!: () => void;
    spendingGate = new Promise<void>((resolve) => { release = resolve; });
    turns.push(
      { kind: 'sse', chunks: sseEnvelope('开始分析', { toolCall: {
        name: 'spending.preview', arguments: { startDate: '2026-09-01', endDate: '2026-09-30' },
      } }) },
      { kind: 'sse', chunks: sseEnvelope('分析已在后台开始') },
    );
    try {
      const second = await createGeneration(conversation, {
        version: 1, clientRequestId: 'history-answer', input: {
          type: 'choice', sourceGenerationId: first.generation!.id,
          questionId: question.id, optionId: question.options[0]!.id,
        },
      });
      const completed = await waitForTerminal(conversation, second.generation!.id);
      expect(completed.status).toBe('completed');
      await waitFor(async () => spendingSignal ? true : null);
      expect(spendingSignal?.aborted).toBe(false);
      release();
      await waitFor(async () => {
        const row = db.prepare('SELECT status FROM ai_analysis_runs ORDER BY created_at DESC LIMIT 1').get() as {status: string} | undefined;
        return row?.status === 'ready' ? true : null;
      });
    } finally { release(); spendingGate = undefined; }
  });
});

describe('complete assistant business workflows', () => {
  function persistedMessages(snapshot: AssistantGenerationSnapshot): readonly AssistantMessageDto[] {
    return snapshot.messages as readonly AssistantMessageDto[];
  }
  function delivery(mode: 'stream' | 'buffered') {
    if (mode === 'buffered') {
      const row = db.prepare('SELECT value_json FROM settings WHERE key = ?').get('ai.provider.v1') as { value_json: string };
      const saved = JSON.parse(row.value_json) as Record<string, unknown>;
      saved['mode'] = 'responses';
      db.prepare('UPDATE settings SET value_json = ? WHERE key = ?').run(JSON.stringify(saved), 'ai.provider.v1');
    }
    return (message: string, toolCall: { name: string; arguments: Record<string, unknown> } | null = null): Turn =>
      mode === 'stream'
        ? { kind: 'sse', chunks: sseEnvelope(message, { toolCall }) }
        : bufferedEnvelope({ message, toolCall, clarification: null });
  }

  async function assertReplayFitsNativeParser(conversation: string, generationId: string): Promise<void> {
    const replay = await inject('GET', `/api/v1/assistant/conversations/${conversation}/generations/${generationId}/events?afterSeq=0`);
    expect(replay.statusCode).toBe(200);
    expect(Buffer.byteLength(replay.body, 'utf8')).toBeLessThan(2 * 1024 * 1024);
    for (const line of replay.body.split('\n')) {
      if (line.startsWith('data:')) expect(Buffer.byteLength(line, 'utf8')).toBeLessThan(64 * 1024);
    }
    for (const frame of replay.body.split('\n\n')) expect(Buffer.byteLength(frame, 'utf8')).toBeLessThan(128 * 1024);
  }

  it('projects long legal read pages into durable SSE cards without exceeding native replay bounds', async () => {
    const insert = db.prepare(`INSERT INTO transactions
      (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
      VALUES (?,0,100,'builtin-expense-food','builtin-default-account',?,?,'[]',0,0,?)`);
    db.transaction(() => {
      for (let index = 0; index < 200; index += 1) insert.run(`long-bill-${index}`, NOW - index, '账'.repeat(4000), NOW);
    })();
    const reply = delivery('stream');
    const conversation = await createConversation();
    turns.push(reply('读取第一页', { name: 'transactions.query', arguments: { limit: 100, offset: 0 } }),
      reply('读取后续范围', { name: 'transactions.query', arguments: { limit: 100, offset: 100 } }), reply('本轮已读取两个范围，长备注仅展示摘要。'));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: 'long-read-pages', input: { type: 'text', text: '查询历史账单并保留分页信息' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.error).toBeNull();
    const results = persistedMessages(finished).flatMap((message) => message.content.result ? [message.content.result] : []);
    expect(results).toHaveLength(2);
    for (const [index, result] of results.entries()) {
      const data = result.data;
      expect(data['total']).toBe(200);
      expect(data['offset']).toBe(index * 100);
      expect(data['pageReducedForDisplay']).toBe(true);
      expect(data['textProjection']).toBeDefined();
      const items = data['items'] as readonly Record<string, unknown>[];
      expect(items.length).toBeGreaterThan(0);
      expect(items.length).toBeLessThan(100);
      expect(data['limit']).toBe(items.length);
      expect(data['nextOffset']).toBe(index * 100 + items.length);
      expect(data['hasMore']).toBe(true);
      expect(items[0]).toMatchObject({ amountCents: 100, noteTruncated: true, noteOriginalUnits: 4000 });
    }
    await assertReplayFitsNativeParser(conversation, started.generation!.id);
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 200 });
  });

  it('requires a smaller write selection before persisting an oversized generation confirmation card', async () => {
    const original = AssistantToolRegistry.prototype.prepare;
    const prepare = vi.spyOn(AssistantToolRegistry.prototype, 'prepare').mockImplementation(async function (this: AssistantToolRegistry, ...args) {
      const prepared = await original.apply(this, args);
      return { ...prepared, preview: { ...prepared.preview, rows: Array.from({ length: 50 }, (_, index) => ({ id: `selected-${index}`, note: '审'.repeat(1000) })) } };
    });
    try {
      const reply = delivery('stream');
      const conversation = await createConversation();
      turns.push(reply('请确认完整计划', { name: 'plan.save', arguments: { monthlyIncomeCents: 800000, essentialMonthlyCents: 300000, reserveBalanceCents: 600000, expectedRevision: 0 } }));
      const started = await createGeneration(conversation, { version: 1, clientRequestId: 'oversized-confirmation', input: { type: 'text', text: '保存计划前先预览' } });
      const finished = await waitForTerminal(conversation, started.generation!.id);
      expect(finished.status).toBe('completed');
      expect(finished.outcome).toBe('answer');
      expect(finished.error).toBeNull();
      expect(JSON.stringify(finished.messages)).toContain('分批确认');
      expect(persistedMessages(finished).some((message) => message.content.card)).toBe(false);
      expect(providerBodies).toHaveLength(1);
      expect(prepare).toHaveBeenCalledTimes(1);
      expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
      expect(db.prepare('SELECT value_json FROM settings WHERE key = ?').get('financial.plan.v1')).toBeUndefined();
      expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
      await assertReplayFitsNativeParser(conversation, started.generation!.id);
    } finally { prepare.mockRestore(); }
  });

  it.each(['stream', 'buffered'] as const)('explains the organization 500-record limit without losing the fixed outcome (%s)', async (mode) => {
    const insert = db.prepare(`INSERT INTO transactions
      (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
      VALUES (?,0,100,'builtin-expense-food','builtin-default-account',?,'','[]',0,0,?)`);
    db.transaction(() => {
      for (let index = 0; index < 501; index += 1) insert.run(`over-cap-${index}`, NOW, NOW);
    })();
    const reply = delivery(mode);
    const conversation = await createConversation();
    turns.push(reply('开始分析这个月的账单', { name: 'spending.preview', arguments: { startDate: '2026-09-01', endDate: '2026-09-30' } }));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: `organization-over-cap-${mode}`, input: { type: 'text', text: '整理全部历史账单' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.error).toBeNull();
    expect(JSON.stringify(finished.messages)).toContain('一次最多整理 500 笔账单');
    expect(JSON.stringify(finished.messages)).toContain('本次尚未启动新任务');
    expect(providerBodies).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM ai_analysis_runs').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 501 });
    await assertReplayFitsNativeParser(conversation, started.generation!.id);
  });

  it('hands a not-ready card back to its actual running task and explains a different-range busy request', async () => {
    db.prepare(`INSERT INTO transactions
      (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
      VALUES ('not-ready-bill',0,100,'builtin-expense-food','builtin-default-account',?,'','[]',0,0,?)`).run(NOW, NOW);
    const reply = delivery('stream');
    const conversation = await createConversation();
    let release!: () => void;
    spendingGate = new Promise<void>((resolve) => { release = resolve; });
    try {
      turns.push(reply('开始分析', { name: 'spending.preview', arguments: { startDate: '2026-09-01', endDate: '2026-09-30' } }));
      const first = await createGeneration(conversation, { version: 1, clientRequestId: 'start-not-ready-task', input: { type: 'text', text: '分析九月账单' } });
      const initial = await waitForTerminal(conversation, first.generation!.id);
      const runResult = persistedMessages(initial).find((message) => message.content.result)?.content.result;
      const run = runResult?.data['run'] as { runId: string };
      await waitFor(async () => spendingSignal ? true : null);
      const before = providerBodies.length;
      turns.push(reply('读取建议', { name: 'spending.card', arguments: { runId: run.runId } }));
      const second = await createGeneration(conversation, { version: 1, clientRequestId: 'read-not-ready-task', input: { type: 'text', text: '现在读取整理建议' } });
      const notReady = await waitForTerminal(conversation, second.generation!.id);
      expect(notReady.status).toBe('completed');
      expect(notReady.outcome).toBe('answer');
      const notReadyResult = persistedMessages(notReady).find((message) => message.content.result)?.content.result;
      expect(notReadyResult?.toolName).toBe('spending.card');
      expect(notReadyResult?.data['run']).toMatchObject({ runId: run.runId, status: 'running' });
      expect(notReadyResult?.data['actions']).toBeUndefined();
      expect(providerBodies.length - before).toBe(1);
      const priorCalls = providerBodies.length;
      turns.push(reply('分析另一个范围', { name: 'spending.preview', arguments: { startDate: '2026-08-01', endDate: '2026-08-31' } }));
      const third = await createGeneration(conversation, { version: 1, clientRequestId: 'busy-different-range', input: { type: 'text', text: '也分析八月账单' } });
      const busy = await waitForTerminal(conversation, third.generation!.id);
      expect(busy.status).toBe('completed');
      expect(busy.error).toBeNull();
      expect(JSON.stringify(busy.messages)).toContain('本次请求的新范围尚未启动');
      expect(providerBodies.length - priorCalls).toBe(1);
      expect(db.prepare('SELECT COUNT(*) AS count FROM ai_analysis_runs').get()).toEqual({ count: 1 });
      expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
      expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 1 });
    } finally { release(); spendingGate = undefined; }
  });

  it.each(['stream', 'buffered'] as const)('hands background organization to a durable task card without model polling (%s)', async (mode) => {
    db.prepare(`INSERT INTO transactions
      (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
      VALUES ('history-bill',0,100,'builtin-expense-food','builtin-default-account',?,'','[]',0,0,?)`).run(NOW, NOW);
    const reply = delivery(mode);
    const conversation = await createConversation();
    let release!: () => void;
    spendingGate = new Promise<void>((resolve) => { release = resolve; });
    turns.push(reply('我会先分析本月历史账单，并生成分类和标签建议。', {
      name: 'spending.preview', arguments: { startDate: '2026-09-01', endDate: '2026-09-30' },
    }), reply('分析仍在后台进行中，我先查询进度。', { name: 'spending.status', arguments: { runId: 'should-never-be-guessed' } }));
    try {
      const started = await createGeneration(conversation, { version: 1, clientRequestId: `background-${mode}`,
        input: { type: 'text', text: '整理这个月的历史账单，先给我分类和标签建议' } });
      const finished = await waitForTerminal(conversation, started.generation!.id);
      expect(finished.status).toBe('completed');
      expect(finished.outcome).toBe('answer');
      expect(finished.error).toBeNull();
      const result = persistedMessages(finished).find((message) => message.content.result)?.content.result;
      expect(result?.toolName).toBe('spending.preview');
      expect(result?.data['run']).toMatchObject({ runId: expect.any(String), status: 'running' });
      expect(turns).toHaveLength(1);
      await waitFor(async () => spendingSignal ? true : null);
      expect(spendingSignal?.aborted).toBe(false);
      expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 1 });
      const history = await inject('GET', `/api/v1/assistant/conversations/${conversation}/messages`);
      expect(history.json().items.some((message: { content: { result?: { data: { run?: unknown } } } }) => message.content.result?.data.run)).toBe(true);
    } finally { release(); spendingGate = undefined; }
  });

  it.each(['stream', 'buffered'] as const)('keeps earlier read facts available through four different tools and a final answer (%s)', async (mode) => {
    const marker = 'unique-history-note-visible-after-all-other-reads';
    db.prepare(`INSERT INTO transactions
      (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
      VALUES ('marker-bill',0,100,'builtin-expense-food','builtin-default-account',?,?,'[]',0,0,?)`).run(NOW, marker, NOW);
    const reply = delivery(mode);
    const conversation = await createConversation();
    turns.push(reply('查询账单', { name: 'transactions.query', arguments: { limit: 1 } }),
      reply('查询物品', { name: 'items.read', arguments: {} }),
      reply('查询四用途资金', { name: 'funds.read', arguments: { view: 'summary' } }),
      reply('查询计划', { name: 'plan.read', arguments: {} }), reply('已核对账单、物品、资金和计划。'));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: `multiple-reads-${mode}`,
      input: { type: 'text', text: '帮我核对账单、物品、四用途资金和计划情况' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.error).toBeNull();
    expect(providerBodies).toHaveLength(5);
    expect(JSON.stringify(providerBodies[4])).toContain(marker);
    expect(persistedMessages(finished).filter((message) => message.kind === 'result')).toHaveLength(4);
    expect(JSON.stringify(finished.messages)).toContain(marker);
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 1 });
  });

  it('prepares and confirms an independent plan only after multiple resource reads', async () => {
    const reply = delivery('stream');
    const conversation = await createConversation();
    turns.push(reply('读取账户', { name: 'master-data.read', arguments: { kind: 'accounts' } }),
      reply('读取当前计划', { name: 'plan.read', arguments: {} }),
      reply('读取资金', { name: 'funds.read', arguments: { view: 'summary' } }),
      reply('预览输入', { name: 'plan.preview', arguments: { monthlyIncomeCents: 800000, essentialMonthlyCents: 300000, reserveBalanceCents: 600000 } }),
      reply('请确认计划', { name: 'plan.save', arguments: { monthlyIncomeCents: 800000, essentialMonthlyCents: 300000, reserveBalanceCents: 600000, expectedRevision: 0 } }));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: 'plan-workflow',
      input: { type: 'text', text: '根据我的账户和资金，规划每月8000收入、3000必要支出、6000储备' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.outcome).toBe('pending-confirmation');
    const card = persistedMessages(finished).find((message) => message.content.card)?.content.card;
    expect(card?.toolName).toBe('plan.save');
    expect(db.prepare('SELECT value_json FROM settings WHERE key = ?').get('financial.plan.v1')).toBeUndefined();
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    const confirmed = await inject('POST', `/api/v1/assistant/actions/${card!.actionId}/confirm`, {});
    expect(confirmed.statusCode).toBe(200);
    expect(confirmed.json().action.status).toBe('confirmed');
    expect(db.prepare('SELECT value_json FROM settings WHERE key = ?').get('financial.plan.v1')).toBeDefined();
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('corrects a typed bad read argument without exposing raw error values or writing the ledger', async () => {
    const reply = delivery('buffered');
    const secretMarker = 'synthetic-value-that-must-not-be-echoed-in-tool-errors';
    const conversation = await createConversation();
    turns.push(reply('查询账户', { name: 'master-data.read', arguments: { kind: secretMarker } }),
      reply('按目录重新查询', { name: 'master-data.read', arguments: { kind: 'accounts' } }), reply('账户已读取，未修改账本。'));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: 'correct-read-args', input: { type: 'text', text: '查询账户' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(JSON.stringify(providerBodies[1])).toContain('TOOL_ARGUMENTS_INVALID');
    expect(JSON.stringify(providerBodies[1])).not.toContain(secretMarker);
    expect(persistedMessages(finished).filter((message) => message.kind === 'result')).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
  });

  it('stops an identical read loop with the already-persisted facts and no extra inference', async () => {
    const reply = delivery('stream');
    const conversation = await createConversation();
    turns.push(reply('读取账户', { name: 'master-data.read', arguments: { kind: 'accounts', limit: 5 } }),
      reply('再读取账户', { name: 'master-data.read', arguments: { limit: 5, kind: 'accounts' } }), reply('不应执行这轮推理'));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: 'repeat-read', input: { type: 'text', text: '查询账户' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.error).toBeNull();
    expect(turns).toHaveLength(1);
    expect(persistedMessages(finished).filter((message) => message.kind === 'result')).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('finishes the bounded decision budget with durable facts visible even to input-only templates', async () => {
    for (let index = 0; index < 9; index += 1) {
      db.prepare(`INSERT INTO transactions
        (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
        VALUES (?,0,100,'builtin-expense-food','builtin-default-account',?,?,'[]',0,0,?)`)
        .run(`budget-bill-${index}`, NOW - index * 1000, index === 0 ? 'first-read-marker-remains-in-custom-input' : `row-${index}`, NOW);
    }
    const reply = delivery('stream');
    const conversation = await createConversation();
    for (let offset = 0; offset < 8; offset += 1) turns.push(reply(`读取第${offset + 1}页`, { name: 'transactions.query', arguments: { limit: 1, offset } }));
    turns.push(reply('不应发生第九次推理'));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: 'bounded-eight-reads', input: { type: 'text', text: '分批查询全部历史' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.error).toBeNull();
    expect(providerBodies).toHaveLength(8);
    expect(turns).toHaveLength(1);
    expect(persistedMessages(finished).filter((message) => message.kind === 'result')).toHaveLength(8);
    const lastBody = providerBodies[7] as { messages: { role: string; content: string }[] };
    const input = JSON.parse(lastBody.messages.find((message) => message.role === 'user')!.content) as { priorMessages: unknown[] };
    expect(JSON.stringify(input.priorMessages)).toContain('first-read-marker-remains-in-custom-input');
  });

  it('retains a valid read card when a subsequent provider request actually fails', async () => {
    const reply = delivery('stream');
    const conversation = await createConversation();
    turns.push(reply('读取账户', { name: 'master-data.read', arguments: { kind: 'accounts' } }), { kind: 'status', status: 503 });
    const started = await createGeneration(conversation, { version: 1, clientRequestId: 'read-then-upstream-failure', input: { type: 'text', text: '查询账户' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('failed');
    expect(persistedMessages(finished).filter((message) => message.kind === 'result')).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });

  it('bounds repeated invalid arguments without executing any business write', async () => {
    const reply = delivery('buffered');
    const conversation = await createConversation();
    for (let index = 0; index < 4; index += 1) turns.push(reply('请核对收入', { name: 'salary.create', arguments: { amountCents: 10000 } }));
    const started = await createGeneration(conversation, { version: 1, clientRequestId: 'bounded-argument-correction', input: { type: 'text', text: '分配收入' } });
    const finished = await waitForTerminal(conversation, started.generation!.id);
    expect(finished.status).toBe('completed');
    expect(finished.error).toBeNull();
    expect(providerBodies).toHaveLength(3);
    expect(turns).toHaveLength(1);
    expect(db.prepare('SELECT COUNT(*) AS count FROM salary_records').get()).toEqual({ count: 0 });
    expect(db.prepare('SELECT COUNT(*) AS count FROM assistant_pending_actions').get()).toEqual({ count: 0 });
  });

  it('applies the same 180-second total deadline to the legacy route while preserving earlier facts', async () => {
    const reply = delivery('buffered');
    const conversation = await createConversation();
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    turns.push(reply('读取账户', { name: 'master-data.read', arguments: { kind: 'accounts' } }),
      { kind: 'gated-envelope', gate, value: { message: '到时限后不应成为成功回答', toolCall: null } });
    const responsePromise = inject('POST', `/api/v1/assistant/conversations/${conversation}/messages`, { text: '查询账户后核对计划' });
    await waitFor(async () => providerBodies.length >= 2 ? true : null);
    currentNow = NOW + 181000;
    release();
    const response = await responsePromise;
    expect(response.statusCode).toBe(200);
    const messages = response.json().items as AssistantMessageDto[];
    expect(messages.some((message) => message.kind === 'result')).toBe(true);
    expect(messages.at(-1)?.kind).toBe('error');
    expect(providerBodies).toHaveLength(2);
    expect(db.prepare('SELECT COUNT(*) AS count FROM transactions').get()).toEqual({ count: 0 });
  });
});

describe('nested provider cancellation', () => {
  it('stops while an advisory read tool waits for its nested provider', async () => {
    const id = await createConversation();
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    turns.push(
      { kind: 'sse', chunks: sseEnvelope('Preparing a monthly explanation', {
        toolCall: { name: 'monthly.evaluate', arguments: {} },
      }) },
      { kind: 'gated-envelope', gate, value: {} },
    );
    const created = await createGeneration(id, {
      version: 1, clientRequestId: 'cancel-nested-provider', input: { type: 'text', text: 'monthly explanation' },
    });
    try {
      await waitFor(async () => providerBodies.length >= 2 ? true : null);
      const started = Date.now();
      const cancelled = await inject('POST', `/api/v1/assistant/conversations/${id}/generations/${created.generation!.id}/cancel`);
      expect(cancelled.statusCode).toBe(200);
      expect(Date.now() - started).toBeLessThan(1000);
      expect(cancelled.json().generation.status).toBe('cancelled');
      expect((db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c).toBe(0);
    } finally {
      release();
    }
  });
});

/**
 * Seeds a visible ledger row plus two live categories with the same normalized name, so
 * `organization.preview` reports at least one `ready` action and `organization.apply`
 * produces a real pending card (never a booking).
 */
function seedOrganizationMerges(): void {
  db.prepare(
    `INSERT INTO transactions
       (id, type, amount_cents, category_id, account_id, date, note, tags_json, is_refund, deleted, updated_at)
     VALUES ('org-tx', 0, 100, 'builtin-expense-food', 'builtin-default-account', ?, '', '[]', 0, 0, ?)`,
  ).run(currentNow, currentNow);
  for (const id of ['org-merge-source', 'org-merge-target']) {
    db.prepare(
      `INSERT INTO categories
         (id, name, type, parent_id, icon, color, sort_order, is_builtin, deleted, updated_at)
       VALUES (?, '同名分类', 0, NULL, 'folder', 1, 20, 0, 0, ?)`,
    ).run(id, currentNow);
  }
}

describe('nested provider cancellation and deadline for a write-tool prepare', () => {
  it('stops while organization.apply waits for its nested provider', async () => {
    const id = await createConversation();
    seedOrganizationMerges();
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    turns.push(
      { kind: 'sse', chunks: sseEnvelope('I will prepare a merge card.', {
        toolCall: { name: 'organization.apply', arguments: { actionIds: [ORG_READY_ACTION_ID] } },
      }) },
      { kind: 'gated-envelope', gate, value: {} },
    );
    const created = await createGeneration(id, {
      version: 1, clientRequestId: 'cancel-nested-write-prepare', input: { type: 'text', text: '整理一下账本' },
    });
    try {
      // The nested provider request is issued by `prepare`, and is gated there.
      await waitFor(async () => providerBodies.length >= 2 ? true : null);
      const started = Date.now();
      const cancelled = await inject('POST', `/api/v1/assistant/conversations/${id}/generations/${created.generation!.id}/cancel`);
      expect(cancelled.statusCode).toBe(200);
      // The Stop must not wait for the nested provider's own timeout.
      expect(Date.now() - started).toBeLessThan(1000);
      expect(cancelled.json().generation.status).toBe('cancelled');
      // No late card, no pending action and no ledger write.
      await new Promise((resolve) => setTimeout(resolve, 30));
      expect((db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c).toBe(1);
      expect((db.prepare('SELECT COUNT(*) AS c FROM assistant_pending_actions').get() as { c: number }).c).toBe(0);
      const cards = db
        .prepare("SELECT COUNT(*) AS c FROM assistant_messages WHERE conversation_id = ? AND role = 'assistant'")
        .get(id) as { c: number };
      expect(cards.c).toBe(0);
    } finally {
      release();
    }
  });

  it('fails the generation when a nested provider prepare outlives the deadline', async () => {
    const id = await createConversation();
    seedOrganizationMerges();
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    turns.push(
      { kind: 'sse', chunks: sseEnvelope('Please confirm this merge.', {
        toolCall: { name: 'organization.apply', arguments: { actionIds: [ORG_READY_ACTION_ID] } },
      }) },
      { kind: 'gated-envelope', gate, value: {} },
    );
    const created = await createGeneration(id, {
      version: 1, clientRequestId: 'deadline-nested-write-prepare', input: { type: 'text', text: '整理一下账本' },
    });
    await waitFor(async () => providerBodies.length >= 2 ? true : null);
    // The nested provider resolved, but the wall clock is now past the 180 s generation
    // deadline: the ready card must not be committed as a completed generation.
    currentNow = NOW + 181_000;
    release();
    const finished = await waitForTerminal(id, created.generation!.id);
    expect(finished.status).toBe('failed');
    expect(finished.outcome).toBeNull();
    expect((db.prepare('SELECT COUNT(*) AS c FROM assistant_pending_actions').get() as { c: number }).c).toBe(0);
    const cards = db
      .prepare("SELECT COUNT(*) AS c FROM assistant_messages WHERE conversation_id = ? AND role = 'assistant'")
      .get(id) as { c: number };
    expect(cards.c).toBe(0);
  });
});

it('labels a noncanonical Chat extraction as buffered before starting provider work', async () => {
  const id = await createConversation();
  const settings = db.prepare('SELECT value_json FROM settings WHERE key = ?').get('ai.provider.v1') as { value_json: string };
  const saved = JSON.parse(settings.value_json) as Record<string, unknown>;
  saved['responsePath'] = 'choices[0].message';
  db.prepare('UPDATE settings SET value_json = ? WHERE key = ?').run(JSON.stringify(saved), 'ai.provider.v1');
  turns.push(bufferedEnvelope({ message: 'buffered', toolCall: null }));
  const result = await createGeneration(id, {
    version: 1, clientRequestId: 'noncanonical-chat-path', input: { type: 'text', text: 'hello' },
  });
  expect(result.generation?.delivery).toBe('buffered');
  await waitForTerminal(id, result.generation!.id);
  expect((providerBodies[0] as Record<string, unknown>)['stream']).not.toBe(true);
});

/**
 * Regression for the device-reported stuck question (task 10-15): a generation that
 * consumes a choice used to copy the source's `answered_option_id`/`answered_at` into its
 * own row at INSERT, so the next generation's own clarification could never be answered
 * (`ASSISTANT_CHOICE_STALE`). Provenance stays in `source_generation_id`, the stored
 * `question_id`/`question_json` and `input_json`, and the consumed answer stays on the
 * source row only.
 */
describe('chained clarification choices', () => {
  /** Serves one turns' clarification prompt, then answers it and serves the next prompt. */
  async function firstTwoHops(
    conversationId: string,
    requestPrefix: string,
  ): Promise<{ genA: AssistantGenerationSnapshot; genB: AssistantGenerationSnapshot; qB: { id: string; options: { id: string; label: string }[] } }> {
    turns.push({
      kind: 'sse',
      chunks: sseEnvelope('请选择分类', { clarification: { question: '分类？', options: ['餐饮', '娱乐'] } }),
    });
    const first = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: `${requestPrefix}_text`,
      input: { type: 'text', text: '午饭' },
    });
    expect(first.statusCode).toBe(202);
    const genA = await waitForTerminal(conversationId, first.generation!.id);
    expect(genA.outcome).toBe('awaiting-choice');
    const qA = clarificationOf(genA);
    // A generation that asks a question has not answered anything yet.
    expect(answerState(genA.id)).toEqual({ answeredOptionId: null, answeredAt: null });

    turns.push({
      kind: 'sse',
      chunks: sseEnvelope('请选择账户', { clarification: { question: '账户？', options: ['微信', '银行卡'] } }),
    });
    const second = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: `${requestPrefix}_choice`,
      input: {
        type: 'choice',
        sourceGenerationId: genA.id,
        questionId: qA.id,
        optionId: qA.options[0]!.id,
      },
    });
    expect(second.statusCode).toBe(202);
    const genB = await waitForTerminal(conversationId, second.generation!.id);
    expect(genB.outcome).toBe('awaiting-choice');

    // The consumption is recorded on the source only...
    expect(answerState(genA.id).answeredOptionId).toBe(qA.options[0]!.id);
    expect(answerState(genA.id).answeredAt).not.toBeNull();
    // ...while the new generation stays unanswered until its own question is consumed.
    expect(answerState(genB.id)).toEqual({ answeredOptionId: null, answeredAt: null });
    // Provenance survives without the answer columns.
    expect(storedInput(genB.id)).toEqual({
      type: 'choice',
      sourceGenerationId: genA.id,
      questionId: qA.id,
      optionId: qA.options[0]!.id,
    });
    return { genA, genB, qB: clarificationOf(genB) };
  }

  it('continues through text -> question A -> choice -> question B -> choice', async () => {
    const conversationId = await createConversation();
    const ledgerBefore = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    const { genA, genB, qB } = await firstTwoHops(conversationId, 'chained_option');

    turns.push({ kind: 'sse', chunks: sseEnvelope('好的，已记录为微信。') });
    const third = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'chained_option_second_answer',
      input: {
        type: 'choice',
        sourceGenerationId: genB.id,
        questionId: qB.id,
        optionId: qB.options[0]!.id,
      },
    });
    expect(third.statusCode).toBe(202);
    const genC = await waitForTerminal(conversationId, third.generation!.id);
    expect(genC.status).toBe('completed');
    expect(genC.outcome).toBe('answer');
    expect((genC.userMessage as { content: { text: string } }).content.text).toBe(qB.options[0]!.label);
    // genC asked nothing, so it never carries an answer of its own either.
    expect(answerState(genB.id).answeredOptionId).toBe(qB.options[0]!.id);
    expect(answerState(genC.id)).toEqual({ answeredOptionId: null, answeredAt: null });

    // A second click on genB's (already consumed) question is stale, even with a fresh id.
    const stale = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'chained_option_second_stale',
      input: {
        type: 'choice',
        sourceGenerationId: genB.id,
        questionId: qB.id,
        optionId: qB.options[1]!.id,
      },
    });
    expect(stale.statusCode).toBe(409);
    expect(stale.error?.code).toBe('ASSISTANT_CHOICE_STALE');

    // genA is likewise consumed and remains rejected.
    const staleA = await createGeneration(conversationId, {
      version: 1,
      clientRequestId: 'chained_option_first_stale',
      input: {
        type: 'choice',
        sourceGenerationId: genA.id,
        questionId: clarificationOf(genA).id,
        optionId: clarificationOf(genA).options[1]!.id,
      },
    });
    expect(staleA.statusCode).toBe(409);
    expect(staleA.error?.code).toBe('ASSISTANT_CHOICE_STALE');

    const ledgerAfter = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    expect(ledgerAfter).toBe(ledgerBefore);
  });

  it('continues through choice-text at the second hop and keeps the replay idempotent', async () => {
    const conversationId = await createConversation();
    const ledgerBefore = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    const { genB, qB } = await firstTwoHops(conversationId, 'chained_freetext');

    const body = {
      version: 1,
      clientRequestId: 'chained_freetext_second_answer',
      input: {
        type: 'choice-text',
        sourceGenerationId: genB.id,
        questionId: qB.id,
        text: 'This is only a test, do not book any expense',
      },
    };
    turns.push({ kind: 'sse', chunks: sseEnvelope('好，按你说的办。') });
    const third = await createGeneration(conversationId, body);
    expect(third.statusCode).toBe(202);
    const genC = await waitForTerminal(conversationId, third.generation!.id);
    expect(genC.status).toBe('completed');
    expect((genC.userMessage as { content: { text: string } }).content.text).toBe(
      'This is only a test, do not book any expense',
    );
    // choice-text records no option id on the source, only the consumption timestamp.
    expect(answerState(genB.id)).toEqual({ answeredOptionId: null, answeredAt: expect.any(Number) });
    expect(answerState(genC.id)).toEqual({ answeredOptionId: null, answeredAt: null });

    const providerCalls = providerBodies.length;
    const replay = await createGeneration(conversationId, body);
    expect(replay.statusCode).toBe(200);
    expect(replay.created).toBe(false);
    expect(replay.generation?.id).toBe(third.generation!.id);
    expect(providerBodies.length).toBe(providerCalls);

    const ledgerAfter = (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
    expect(ledgerAfter).toBe(ledgerBefore);
  });
});

describe('live execution trace', () => {
  it('exposes the provider wait before the first token and finishes the same step before the result', async () => {
    const conversationId = await createConversation();
    let release!: () => void;
    const gate = new Promise<void>(resolve => { release = resolve; });
    turns.push({ kind: 'sse', chunks: sseEnvelope('mock private response'), gate });
    const created = await createGeneration(conversationId, {
      version: 1, clientRequestId: 'trace_visibility', input: { type: 'text', text: 'mock private prompt' },
    });
    const id = created.generation!.id;
    const url = `/api/v1/assistant/conversations/${conversationId}/generations/${id}/trace`;
    let live: Awaited<ReturnType<typeof inject>>;
    try {
      await waitFor(async () => providerBodies.length ? true : null);
      live = await inject('GET', url);
    } finally { release(); }
    await waitForTerminal(conversationId, id);
    const final = await inject('GET', url);
    expect(live.statusCode).toBe(200);
    expect(live.json().generationStatus).toBe('running');
    expect(final.json().generationStatus).toBe('completed');
    expect(live.json().items).toMatchObject([{ kind: 'thinking', status: 'running', finishedAt: null }]);
    expect(final.json().items).toMatchObject([
      { id: live.json().items[0].id, kind: 'thinking', status: 'ok' },
      { kind: 'result', status: 'ok' },
    ]);
    expect(final.body).not.toContain('mock private');
    expect(providerBodies).toHaveLength(1);
  });
});
