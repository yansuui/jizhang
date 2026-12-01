import Database from 'better-sqlite3';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { AiConfigService } from '../src/services/ai-config-service.js';
import { AiProviderService } from '../src/services/ai-provider-service.js';
import { AiResponseInvalidError, type AiPromptContext, type StoredAiProviderConfig } from '../src/services/ai-types.js';

const KEY = 'ab'.repeat(32);
const SECRET = 'protocol-test-key';
const context: AiPromptContext = {
  feature: 'assistant', input: '查看本月支出', model: 'test-model', today: '2026-11-30',
  accounts: [], categories: [], facts: { source: 'server-facts' }, responseSchema: { type: 'object' },
};
const answer = { message: '请先核对本月支出。', toolCall: null };

function config(overrides: Partial<StoredAiProviderConfig> = {}): StoredAiProviderConfig {
  return {
    version: 1, enabled: true, mode: 'responses', name: 'test',
    url: 'https://provider.example/v1/responses', method: 'POST', model: 'test-model', timeoutMs: 3_000,
    headers: {}, auth: { kind: 'bearer' }, bodyTemplate: null, responsePath: 'output_text',
    encryptedSecret: null, updatedAt: 1, ...overrides,
  };
}

function provider(payload: unknown) {
  const fetchImpl = vi.fn<typeof fetch>(async () => new Response(JSON.stringify(payload), {
    status: 200, headers: { 'content-type': 'application/json' },
  }));
  return { service: new AiProviderService(fetchImpl), fetchImpl };
}

let db: Db | undefined;
afterEach(() => { if (db) { closeDatabase(db); db = undefined; } });

function settings() {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  return new AiConfigService(db, { aiEncryptionKey: KEY, production: false, now: () => 1 });
}

describe('Anthropic configuration', () => {
  it('round-trips native mode with encrypted x-api-key auth and a text response default', () => {
    const service = settings();
    const summary = service.save({
      mode: 'anthropic', enabled: true, url: 'https://api.anthropic.com/v1/messages',
      model: 'test-model', secret: SECRET,
    });
    expect(summary).toMatchObject({ mode: 'anthropic', auth: { kind: 'header', headerName: 'x-api-key' }, responsePath: 'content[0].text', hasSecret: true });
    expect(JSON.stringify(summary)).not.toContain(SECRET);
    expect(service.summary()).toEqual(summary);
    expect(service.getSecretOrThrow(service.getStoredOrThrow())).toBe(SECRET);
    service.save({ model: 'second-model' });
    expect(service.getSecretOrThrow(service.getStoredOrThrow())).toBe(SECRET);
  });

  it('switches only recognized protocol defaults and preserves explicit advanced overrides', () => {
    const service = settings();
    service.save({ mode: 'chat-completions', enabled: true, url: 'https://provider.example/v1/chat/completions', model: 'test', secret: SECRET });
    expect(service.save({ mode: 'anthropic', url: 'https://provider.example/v1/messages' })).toMatchObject({
      auth: { kind: 'header', headerName: 'x-api-key' }, responsePath: 'content[0].text',
    });
    expect(service.save({ mode: 'responses', url: 'https://provider.example/v1/responses' })).toMatchObject({ auth: { kind: 'bearer' }, responsePath: 'output_text' });
    service.save({ auth: { kind: 'none' }, responsePath: 'gateway.text' });
    expect(service.save({ mode: 'anthropic', url: 'https://provider.example/v1/messages' })).toMatchObject({ auth: { kind: 'none' }, responsePath: 'gateway.text' });
  });

  it('permits the encrypted x-api-key authentication slot while still refusing plaintext credential headers and cookies', () => {
    const service = settings();
    expect(() => service.save({ enabled: false, mode: 'anthropic', auth: { kind: 'header', headerName: 'X-API-Key' } })).not.toThrow();
    for (const headerName of ['Cookie', 'Set-Cookie']) {
      expect(() => service.save({ auth: { kind: 'header', headerName } })).toThrow();
    }
    expect(() => service.save({ headers: { 'x-api-key': SECRET } })).toThrow();
  });
});

describe('native provider protocol bodies and replies', () => {
  it('reads raw Responses output after reasoning and combines every text block', async () => {
    const text = JSON.stringify(answer);
    const { service, fetchImpl } = provider({ status: 'completed', output: [
      { type: 'reasoning', summary: [] },
      { type: 'message', role: 'assistant', status: 'completed', content: [
        { type: 'output_text', text: text.slice(0, 15) }, { type: 'output_text', text: text.slice(15) },
      ] },
    ] });
    expect(await service.complete(config(), SECRET, context)).toEqual(answer);
    const body = JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body)) as Record<string, unknown>;
    expect(body).toMatchObject({ model: 'test-model', input: context.input });
    expect(body['instructions']).toContain('server-facts');
    expect(body).not.toHaveProperty('temperature');
  });

  it('selects the final Responses answer instead of concatenating intermediate commentary', async () => {
    const { service } = provider({ status: 'completed', output: [
      { type: 'reasoning', summary: [] },
      { type: 'message', role: 'assistant', status: 'completed', phase: 'commentary', content: [
        { type: 'output_text', text: '我先查看本月支出。' },
      ] },
      { type: 'message', role: 'assistant', status: 'completed', phase: 'final_answer', content: [
        { type: 'output_text', text: JSON.stringify(answer) },
      ] },
    ] });
    expect(await service.complete(config(), SECRET, context)).toEqual(answer);
  });

  it('prefers explicit final Responses text over unphased gateway text', async () => {
    const { service } = provider({ status: 'completed', output: [
      { type: 'message', role: 'assistant', content: [{ type: 'output_text', text: 'gateway progress' }] },
      { type: 'message', role: 'assistant', phase: 'final_answer', content: [{ type: 'output_text', text: JSON.stringify(answer) }] },
    ] });
    expect(await service.complete(config(), SECRET, context)).toEqual(answer);
  });

  it.each([
    { phase: 'commentary', content: [{ type: 'output_text', text: JSON.stringify(answer) }] },
    { phase: 'unsupported', content: [{ type: 'output_text', text: JSON.stringify(answer) }] },
    { phase: 'final_answer', content: [] },
    { phase: 'commentary', content: [{ type: 'refusal', refusal: 'private refusal' }] },
  ])('never treats non-final or invalid phase output as a successful Responses answer %#', async (item) => {
    const payload = { status: 'completed', output: [{ type: 'message', role: 'assistant', status: 'completed', ...item }] };
    await expect(provider(payload).service.complete(config(), SECRET, context)).rejects.toBeInstanceOf(AiResponseInvalidError);
  });

  it.each(['empty', 'incomplete', 'refusal'] as const)('does not fall back to legacy text when an explicit final Responses message is %s', async (kind) => {
    const payload = { status: 'completed', output: [
      { type: 'message', role: 'assistant', phase: null, content: [{ type: 'output_text', text: JSON.stringify(answer) }] },
      { type: 'message', role: 'assistant', phase: 'final_answer', status: kind === 'incomplete' ? 'incomplete' : 'completed', content:
        kind === 'empty' ? [] : kind === 'refusal' ? [{ type: 'refusal', refusal: 'private refusal' }] : [{ type: 'output_text', text: JSON.stringify(answer) }],
      },
    ] };
    await expect(provider(payload).service.complete(config(), SECRET, context)).rejects.toBeInstanceOf(AiResponseInvalidError);
  });

  it('retains gateway output_text and explicit response paths', async () => {
    expect(await provider({ output_text: JSON.stringify(answer) }).service.complete(config(), SECRET, context)).toEqual(answer);
    expect(await provider({ result: JSON.stringify(answer) }).service.complete(config({ responsePath: 'result' }), SECRET, context)).toEqual(answer);
  });

  it.each([
    { status: 'incomplete', output_text: JSON.stringify(answer) },
    { status: 'failed', output_text: JSON.stringify(answer) },
    { status: 'completed', output: [{ type: 'message', role: 'assistant', content: [{ type: 'refusal', refusal: 'private upstream message' }] }] },
    { status: 'completed', output: [{ type: 'reasoning', summary: [] }] },
    { status: 'completed', output: [{ type: 'message', role: 'assistant', content: [{ type: 'output_text', text: 42 }] }] },
  ])('rejects incomplete/refused/malformed Responses envelopes %#', async (payload) => {
    await expect(provider(payload).service.complete(config(), SECRET, context)).rejects.toBeInstanceOf(AiResponseInvalidError);
  });

  it('sends Anthropic system/messages/max_tokens and version plus encrypted header auth', async () => {
    const text = JSON.stringify(answer);
    const { service, fetchImpl } = provider({ type: 'message', stop_reason: 'end_turn', content: [
      { type: 'thinking', thinking: 'hidden' },
      { type: 'text', text: text.slice(0, 15) }, { type: 'text', text: text.slice(15) },
    ] });
    const native = config({ mode: 'anthropic', url: 'https://provider.example/v1/messages', responsePath: 'content[0].text', auth: { kind: 'header', headerName: 'x-api-key' } });
    expect(await service.complete(native, SECRET, context)).toEqual(answer);
    const init = fetchImpl.mock.calls[0]?.[1];
    const headers = new Headers(init?.headers);
    expect(headers.get('x-api-key')).toBe(SECRET);
    expect(headers.has('authorization')).toBe(false);
    expect(headers.get('anthropic-version')).toBe('2023-06-01');
    const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
    expect(body).toMatchObject({ model: 'test-model', max_tokens: 8192, messages: [{ role: 'user', content: context.input }] });
    expect(body['system']).toContain('server-facts');
    expect(body).not.toHaveProperty('response_format');
    expect(body).not.toHaveProperty('temperature');
    expect(body).not.toHaveProperty('stream');
    expect(await service.openStream(native, SECRET, context)).toBeNull();
  });

  it.each(['max_tokens', 'tool_use', 'refusal', 'pause_turn'])('refuses incomplete/unsupported Anthropic stop reason %s', async (stopReason) => {
    const native = config({ mode: 'anthropic', responsePath: 'content[0].text' });
    await expect(provider({ stop_reason: stopReason, content: [{ type: 'text', text: JSON.stringify(answer) }] }).service.complete(native, SECRET, context)).rejects.toBeInstanceOf(AiResponseInvalidError);
  });

  it('preserves an explicit Anthropic gateway response path and version override', async () => {
    const { service, fetchImpl } = provider({ result: JSON.stringify(answer) });
    expect(await service.complete(config({ mode: 'anthropic', responsePath: 'result', headers: { 'Anthropic-Version': 'custom-version' } }), SECRET, context)).toEqual(answer);
    expect(new Headers(fetchImpl.mock.calls[0]?.[1]?.headers).get('anthropic-version')).toBe('custom-version');
  });

  it('discovers Anthropic models on the saved prefix with version/auth and no inference', async () => {
    const { service, fetchImpl } = provider({ data: [{ id: ' model-one ' }, { id: 'model-one' }, { id: 'model-two' }], has_more: false });
    expect(await service.listModels(config({ mode: 'anthropic', url: 'https://provider.example/gateway/v1/messages?route=one', auth: { kind: 'header', headerName: 'x-api-key' } }), SECRET)).toEqual({ items: [{ id: 'model-one' }, { id: 'model-two' }] });
    const [url, init] = fetchImpl.mock.calls[0] ?? [];
    expect(url).toBe('https://provider.example/gateway/v1/models?route=one');
    expect(init?.method).toBe('GET');
    expect(init?.body).toBeUndefined();
    expect(new Headers(init?.headers).get('x-api-key')).toBe(SECRET);
    expect(new Headers(init?.headers).get('anthropic-version')).toBe('2023-06-01');
  });

  it('follows Anthropic metadata cursors on the same origin and deduplicates the complete list', async () => {
    const fetchImpl = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(new Response(JSON.stringify({ data: [{ id: 'one' }], has_more: true, last_id: 'one' })))
      .mockResolvedValueOnce(new Response(JSON.stringify({ data: [{ id: 'one' }, { id: 'two' }], has_more: false, last_id: 'two' })));
    const service = new AiProviderService(fetchImpl);
    expect(await service.listModels(config({ mode: 'anthropic', url: 'https://provider.example/gateway/v1/messages?route=one' }), SECRET)).toEqual({ items: [{ id: 'one' }, { id: 'two' }] });
    expect(fetchImpl).toHaveBeenCalledTimes(2);
    expect(fetchImpl.mock.calls[1]?.[0]).toBe('https://provider.example/gateway/v1/models?route=one&after_id=one');
    expect(fetchImpl.mock.calls.every(([, init]) => init?.method === 'GET' && init.body === undefined)).toBe(true);
  });

  it('rejects repeated Anthropic cursors instead of looping or publishing a partial list', async () => {
    const { service, fetchImpl } = provider({ data: [{ id: 'one' }], has_more: true, last_id: 'one' });
    await expect(service.listModels(config({ mode: 'anthropic', url: 'https://provider.example/v1/messages' }), SECRET)).rejects.toMatchObject({ code: 'AI_RESPONSE_INVALID' });
    expect(fetchImpl).toHaveBeenCalledTimes(2);
  });

  it('does not silently publish a partial Anthropic model list', async () => {
    await expect(provider({ data: [{ id: 'one' }], has_more: true }).service.listModels(config({ mode: 'anthropic', url: 'https://provider.example/v1/messages' }), SECRET)).rejects.toMatchObject({ code: 'AI_RESPONSE_INVALID' });
  });
});
