import Database from 'better-sqlite3';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { describe, expect, it, vi } from 'vitest';
import { closeDatabase, initializeDatabase } from '../src/db/index.js';
import { AiConfigService } from '../src/services/ai-config-service.js';
import { AiProviderService } from '../src/services/ai-provider-service.js';
import type { AiPromptContext, StoredAiProviderConfig } from '../src/services/ai-types.js';

const context: AiPromptContext = {
  feature: 'assistant', input: '查看支出', model: 'test-model', today: '2026-12-11',
  accounts: [], categories: [], responseSchema: { type: 'object' },
};
const answer = { message: '请核对支出。', toolCall: null };
const credential = 'synthetic-provider-credential';

function config(overrides: Partial<StoredAiProviderConfig> = {}): StoredAiProviderConfig {
  return {
    version: 1, enabled: true, mode: 'responses', name: 'test',
    url: 'https://provider.example.test/v1/responses', method: 'POST', model: 'test-model',
    timeoutMs: 3_000, headers: {}, auth: { kind: 'none' }, bodyTemplate: null,
    responsePath: 'output_text', encryptedSecret: null, updatedAt: 1, ...overrides,
  };
}

function provider(payload: unknown = { output_text: JSON.stringify(answer) }) {
  const fetchImpl = vi.fn<typeof fetch>(async () => new Response(JSON.stringify(payload), {
    status: 200, headers: { 'content-type': 'application/json' },
  }));
  return { service: new AiProviderService(fetchImpl), fetchImpl };
}

function captured(fetchImpl: ReturnType<typeof provider>['fetchImpl']) {
  return new Headers(fetchImpl.mock.calls[0]?.[1]?.headers);
}

// Local, no-I/O transcription of the decisive pure classifier rules, not a running Magpie.
// Source: yetone/magpie@0519686e6bca51d32e843840c9ee335f536d3ea8
// internal/usage/usage.go:534-597; agent/agents.go:32-39; agent/dsh.go:149-152.
// This DSH/OpenCode subset proves attribution only; path/key/special-client precedence
// in internal/gateway/gateway.go:96-155 and the deployed version remain separate acceptance.
const known = [
  { id: 'dsh', names: ['dsh', 'deepseek-harness'], prefixes: ['deepseek-harness'] },
  { id: 'opencode', names: ['opencode', 'oc'], prefixes: ['opencode'] },
];
const libraries = new Set(['node', 'curl', 'openai', 'google-genai-sdk', 'python-httpx', 'undici']);
function knownAgent(name: string): string | undefined {
  const lower = name.toLowerCase();
  return known.find((entry) => entry.names.includes(lower))?.id
    ?? known.find((entry) => entry.prefixes.some((prefix) => lower.startsWith(prefix)))?.id;
}
function magpieAgentOf(raw: string): string {
  const ua = raw.trim();
  const name = ua.split('/')[0]!.split(' ')[0]!;
  const lower = name.toLowerCase();
  const direct = knownAgent(name);
  if (direct) return direct;
  const browser = lower === 'mozilla' && ua[name.length] === '/';
  if (browser || libraries.has(lower)) {
    let outside = ''; let depth = 0;
    for (const character of ua) {
      if (character === '(') depth += 1;
      else if (character === ')' && depth > 0) depth -= 1;
      else if (depth === 0) outside += character;
    }
    for (const product of outside.split(/[ ,]+/u).filter(Boolean).slice(1)) {
      const next = product.split('/')[0]!;
      if (!libraries.has(next.toLowerCase())) {
        const id = knownAgent(next);
        if (id) return id;
      }
    }
  }
  return name === '' || browser ? 'other' : name;
}

describe('assistant Provider attribution', () => {
  it('supplies the registered dsh identity instead of an implicit Node client', async () => {
    const { service, fetchImpl } = provider();
    expect(await service.complete(config(), null, context)).toEqual(answer);
    expect(captured(fetchImpl).get('user-agent')).toBe('dsh');
    expect(magpieAgentOf(captured(fetchImpl).get('user-agent')!)).toBe('dsh');
  });

  it.each(['User-Agent', 'user-agent', 'uSeR-aGeNt'])('forces assistant attribution over saved %s', async (name) => {
    const { service, fetchImpl } = provider();
    const saved = config({ headers: { [name]: 'node', 'X-Route': 'fixture' } });
    expect(await service.complete(saved, null, context)).toEqual(answer);
    expect(captured(fetchImpl).get('user-agent')).toBe('dsh');
    expect(captured(fetchImpl).get('x-route')).toBe('fixture');
    expect(saved.headers).toEqual({ [name]: 'node', 'X-Route': 'fixture' });
  });

  it('replaces duplicate UA casing without concatenating another identity', async () => {
    const { service, fetchImpl } = provider();
    await service.complete(config({ headers: { 'User-Agent': 'node', 'USER-AGENT': 'curl' } }), null, context);
    expect(captured(fetchImpl).get('user-agent')).toBe('dsh');
  });

  it('keeps non-assistant explicit UA and buffered request semantics', async () => {
    const { service, fetchImpl } = provider();
    await service.complete(config({ headers: { 'user-agent': 'jizhang/fixture' } }), null,
      { ...context, feature: 'monthly-evaluation' });
    expect(captured(fetchImpl).get('user-agent')).toBe('jizhang/fixture');
    expect(JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body))).not.toHaveProperty('stream', true);
  });

  it.each([undefined, 'jizhang/metadata'])('uses default or explicit metadata UA %s without inference', async (ua) => {
    const { service, fetchImpl } = provider({ data: [{ id: 'test-model' }] });
    await service.listModels(config({ headers: ua === undefined ? {} : { 'user-agent': ua } }), null);
    expect(captured(fetchImpl).get('user-agent')).toBe(ua ?? 'dsh');
    expect(fetchImpl.mock.calls[0]?.[1]).toMatchObject({ method: 'GET' });
    expect(fetchImpl.mock.calls[0]?.[1]?.body).toBeUndefined();
  });

  it.each(['bearer', 'header', 'none'] as const)('preserves %s supplier authentication', async (kind) => {
    const { service, fetchImpl } = provider();
    await service.complete(config({ auth: kind === 'header' ? { kind, headerName: 'X-Credential' } : { kind } }),
      kind === 'none' ? null : credential, context);
    const headers = captured(fetchImpl);
    expect(headers.get('user-agent')).toBe('dsh');
    expect(headers.get('authorization')).toBe(kind === 'bearer' ? `Bearer ${credential}` : null);
    expect(headers.get('x-credential')).toBe(kind === 'header' ? credential : null);
    for (const name of ['x-dsh-auth-token', 'x-deepseek-harness-user-id', 'x-deepseek-harness-session-id', 'x-deepseek-harness-compact']) {
      expect(headers.has(name)).toBe(false);
    }
  });

  it.each(['User-Agent', 'uSeR-aGeNt'])('rejects reserved assistant authentication slot %s before I/O', async (headerName) => {
    const { service, fetchImpl } = provider();
    await expect(service.complete(config({ auth: { kind: 'header', headerName } }), credential, context))
      .rejects.toMatchObject({ code: 'AI_CONFIG_INVALID' });
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('preserves a valid __proto__ custom authentication header for a non-assistant request', async () => {
    const { service, fetchImpl } = provider();
    expect(await service.complete(config({ auth: { kind: 'header', headerName: '__proto__' },
      headers: { 'user-agent': 'jizhang/fixture' } }), credential, { ...context, feature: 'monthly-evaluation' })).toEqual(answer);
    expect(captured(fetchImpl).get('__proto__')).toBe(credential);
    expect(captured(fetchImpl).get('user-agent')).toBe('jizhang/fixture');
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it('preserves Anthropic encrypted header auth and explicit version', async () => {
    const { service, fetchImpl } = provider({ stop_reason: 'end_turn', content: [{ type: 'text', text: JSON.stringify(answer) }] });
    await service.complete(config({ mode: 'anthropic', url: 'https://provider.example.test/v1/messages',
      responsePath: 'content[0].text', auth: { kind: 'header', headerName: 'x-api-key' },
      headers: { 'Anthropic-Version': 'fixture-version', 'User-Agent': 'node' } }), credential, context);
    expect(captured(fetchImpl).get('x-api-key')).toBe(credential);
    expect(captured(fetchImpl).get('anthropic-version')).toBe('fixture-version');
    expect(captured(fetchImpl).get('user-agent')).toBe('dsh');
  });

  it.each(['accept', 'Accept', 'ACCEPT'])('stream owns one SSE Accept over saved %s', async (name) => {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response('', {
      status: 200, headers: { 'content-type': 'text/event-stream' },
    }));
    const opened = await new AiProviderService(fetchImpl).openStream(config({
      headers: { [name]: 'application/json', 'user-agent': 'node', 'X-Route': 'fixture' },
    }), null, context);
    try {
      expect(opened).not.toBeNull();
      const headers = new Headers(fetchImpl.mock.calls[0]?.[1]?.headers);
      expect(headers.get('accept')).toBe('text/event-stream');
      expect(headers.get('user-agent')).toBe('dsh');
      expect(headers.get('x-route')).toBe('fixture');
    } finally { opened?.cancel(); opened?.dispose(); }
  });

  it('rejects stream authentication in the reserved Accept slot before I/O', async () => {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response('', { status: 200, headers: { 'content-type': 'text/event-stream' } }));
    await expect(new AiProviderService(fetchImpl).openStream(config({ auth: { kind: 'header', headerName: 'aCcEpT' } }), credential, context))
      .rejects.toMatchObject({ code: 'AI_CONFIG_INVALID' });
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('keeps saved headers and encrypted credential through an unrelated edit', async () => {
    const db = new Database(':memory:'); db.pragma('foreign_keys = ON'); initializeDatabase(db, null);
    try {
      const settings = new AiConfigService(db, { aiEncryptionKey: 'ab'.repeat(32), production: false, now: () => 1 });
      settings.save({ enabled: true, mode: 'responses', url: 'https://provider.example.test/v1/responses',
        model: 'test-model', secret: credential, headers: { 'user-agent': 'node', 'X-Route': 'fixture' } });
      settings.save({ model: 'second-model' });
      const saved = settings.getStoredOrThrow();
      expect(saved.headers).toEqual({ 'user-agent': 'node', 'X-Route': 'fixture' });
      expect(settings.getSecretOrThrow(saved)).toBe(credential);
      expect(settings.summary().hasSecret).toBe(true);
      const { service, fetchImpl } = provider();
      await service.complete(saved, settings.getSecretOrThrow(saved), context);
      expect(captured(fetchImpl).get('user-agent')).toBe('dsh');
      expect(captured(fetchImpl).get('authorization')).toBe(`Bearer ${credential}`);
    } finally { closeDatabase(db); }
  });

  it('observes one fixed assistant UA and preserved special authentication on an isolated wire', async () => {
    let receivedUA: string | undefined; let receivedAuth: string | undefined; let uaCount = 0;
    const server = createServer((request, response) => {
      receivedUA = request.headers['user-agent'];
      uaCount = request.rawHeaders.filter((_, index) => index % 2 === 0 && request.rawHeaders[index]!.toLowerCase() === 'user-agent').length;
      const authPosition = request.rawHeaders.findIndex((value, index) => index % 2 === 0 && value.toLowerCase() === '__proto__');
      receivedAuth = authPosition >= 0 ? request.rawHeaders[authPosition + 1] : undefined;
      response.setHeader('Content-Type', 'application/json');
      response.end(JSON.stringify({ output_text: JSON.stringify(answer) }));
    });
    server.listen(0, '127.0.0.1'); await once(server, 'listening');
    try {
      const address = server.address();
      if (address === null || typeof address === 'string') throw new Error('missing loopback address');
      await new AiProviderService().complete(config({ url: `http://127.0.0.1:${address.port}/v1/responses`,
        headers: { 'User-Agent': 'node', 'USER-AGENT': 'curl' }, auth: { kind: 'header', headerName: '__proto__' } }), credential, context);
      expect(receivedUA).toBe('dsh'); expect(uaCount).toBe(1);
      expect(receivedAuth).toBe(credential);
      expect(magpieAgentOf(receivedUA!)).toBe('dsh');
    } finally { server.closeAllConnections(); await new Promise<void>((resolve) => server.close(() => resolve())); }
  });
});

describe('pinned Magpie attribution subset', () => {
  it.each([
    ['dsh', 'dsh'], [' DSH ', 'dsh'], ['deepseek-harness/0.2.2-rc.5 (+https://github.com/deepseek-ai/deepseek-harness)', 'dsh'],
    ['opencode/1.0', 'opencode'], ['OC', 'opencode'], ['node', 'node'], ['jizhang-assistant/0.1.0', 'jizhang-assistant'],
    ['node/22 deepseek-harness/0.2', 'dsh'], ['google-genai-sdk/2 gl-node/25, deepseek-harness/0.2 (+https://example.test)', 'dsh'],
    ['node/22 (+deepseek-harness/0.2)', 'node'], ['unrelated-deepseek-harness/0.2', 'unrelated-deepseek-harness'],
    ['jizhang/1 deepseek-harness/0.2', 'jizhang'], ['', 'other'], ['Mozilla/5.0 (fixture)', 'other'],
  ])('classifies %s as %s without executing a gateway', (ua, expected) => {
    expect(magpieAgentOf(ua)).toBe(expected);
  });
});
