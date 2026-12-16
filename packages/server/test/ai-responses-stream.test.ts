import { afterEach, describe, expect, it, vi } from 'vitest';
import { AiProviderService, AiProviderStream } from '../src/services/ai-provider-service.js';
import { MAX_STREAM_LINE_BYTES, MAX_STREAM_TOTAL_BYTES } from '../src/services/assistant-stream-types.js';
import type { AiPromptContext, StoredAiProviderConfig } from '../src/services/ai-types.js';

const context: AiPromptContext = {
  feature: 'assistant', input: '查看支出', model: 'test-model', today: '2026-12-11',
  accounts: [], categories: [], responseSchema: { type: 'object' },
};
const nativeConfig: StoredAiProviderConfig = {
  version: 1, enabled: true, mode: 'responses', name: 'test',
  url: 'https://provider.example.test/v1/responses', method: 'POST', model: 'test-model',
  timeoutMs: 3_000, headers: {}, auth: { kind: 'none' }, bodyTemplate: null,
  responsePath: 'output_text', encryptedSecret: null, updatedAt: 1,
};
const encoder = new TextEncoder();
const cleanup: Array<() => void> = [];
afterEach(() => { for (const release of cleanup.splice(0)) release(); });
type NativeEvent = Record<string, unknown> & { type: string };

function envelope(message: string, toolCall: unknown = null): string { return JSON.stringify({ message, toolCall }); }
function item(text: string, phase: string | null | undefined = undefined, id = 'msg_1') {
  const selectedPhase = arguments.length === 1 ? 'final_answer' : phase;
  return { id, type: 'message', role: 'assistant', status: 'completed',
    ...(selectedPhase === undefined ? {} : { phase: selectedPhase }), content: [{ type: 'output_text', text, annotations: [] }] };
}
function response(status: string, output: unknown[] = []) {
  return { id: 'resp_1', object: 'response', created_at: 1, model: 'test-model', status,
    error: null, incomplete_details: null, output };
}
function itemEvents(text: string, phase: string | null | undefined, index = 0, id = 'msg_1', fragments = [text]): NativeEvent[] {
  return [
    { type: 'response.output_item.added', output_index: index, item: { ...item('', phase, id), status: 'in_progress', content: [] } },
    { type: 'response.content_part.added', item_id: id, output_index: index, content_index: 0,
      part: { type: 'output_text', text: '', annotations: [] } },
    ...fragments.map((delta) => ({ type: 'response.output_text.delta', item_id: id, output_index: index, content_index: 0, delta })),
    { type: 'response.output_text.done', item_id: id, output_index: index, content_index: 0, text },
    { type: 'response.content_part.done', item_id: id, output_index: index, content_index: 0,
      part: { type: 'output_text', text, annotations: [] } },
    { type: 'response.output_item.done', output_index: index, item: item(text, phase, id) },
  ];
}
function events(text: string, phase: string | null | undefined = undefined, fragments = [text]): NativeEvent[] {
  const selectedPhase = arguments.length === 1 ? 'final_answer' : phase;
  return [
    { type: 'response.created', response: response('in_progress') },
    { type: 'response.in_progress', response: response('in_progress') },
    ...itemEvents(text, selectedPhase, 0, 'msg_1', fragments),
    { type: 'response.completed', response: response('completed', [item(text, selectedPhase)]) },
  ];
}
function encode(eventsToEncode: NativeEvent[]): Uint8Array {
  return encoder.encode(eventsToEncode.map((event, index) => `event: ${event.type}\ndata: ${JSON.stringify({ sequence_number: index, ...event })}\n\n`).join(''));
}
function body(eventsToEncode: NativeEvent[], close = true): ReadableStream<Uint8Array> {
  return new ReadableStream({ start(controller) { controller.enqueue(encode(eventsToEncode)); if (close) controller.close(); } });
}
async function open(source: ReadableStream<Uint8Array>, timeoutMs = 3_000) {
  const fetchImpl = vi.fn<typeof fetch>(async () => new Response(source, {
    status: 200, headers: { 'content-type': 'text/event-stream; charset=utf-8' },
  }));
  const opened = await new AiProviderService(fetchImpl).openStream(nativeConfig, null, context);
  expect(opened).not.toBeNull();
  if (opened === null) throw new Error('native Responses stream was not opened');
  const stream = new AiProviderStream(opened.body.getReader(), {
    step: 0, contentPath: opened.contentPath, streamTotalTimeoutMs: timeoutMs,
    onDone: () => undefined, onError: () => undefined,
  });
  cleanup.push(() => { stream.cancel(); opened.cancel(); opened.dispose(); });
  return { stream, opened, fetchImpl };
}
async function drain(stream: AiProviderStream): Promise<string> {
  const chunks: string[] = [];
  for (;;) { const text = await stream.next(); if (text === null) return chunks.join(''); chunks.push(text); }
}
async function expectInvalid(input: NativeEvent[] | ReadableStream<Uint8Array>) {
  const { stream, fetchImpl } = await open(Array.isArray(input) ? body(input) : input);
  await expect(drain(stream)).rejects.toThrow();
  expect(fetchImpl).toHaveBeenCalledTimes(1);
}

describe('native Responses Provider stream', () => {
  it('opens one genuine native Responses request with stream true', async () => {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response('', {
      status: 200, headers: { 'content-type': 'text/event-stream' },
    }));
    const opened = await new AiProviderService(fetchImpl).openStream(nativeConfig, null, context);
    try {
      expect(opened).not.toBeNull(); expect(fetchImpl).toHaveBeenCalledTimes(1);
      const request = JSON.parse(String(fetchImpl.mock.calls[0]?.[1]?.body));
      expect(request).toMatchObject({ model: 'test-model', stream: true });
      expect(request).not.toHaveProperty('messages'); expect(request).not.toHaveProperty('temperature');
    } finally { opened?.cancel(); opened?.dispose(); }
  });

  it('delivers final-phase decoded message text before native completion', async () => {
    let controller!: ReadableStreamDefaultController<Uint8Array>;
    const source = new ReadableStream<Uint8Array>({ start(value) { controller = value; } });
    const raw = envelope('先看这里，再看后面。');
    const split = raw.indexOf('，');
    const full = events(raw, 'final_answer', [raw.slice(0, split), raw.slice(split)]);
    const firstDelta = full.findIndex((event) => event.type === 'response.output_text.delta');
    const { stream } = await open(source);
    controller.enqueue(encode(full.slice(0, firstDelta + 1)));
    let early = '';
    while (early.length < '先看这里'.length) { const next = await stream.next(); expect(next).not.toBeNull(); early += next!; }
    expect(early).toBe('先看这里');
    controller.enqueue(encode(full.slice(firstDelta + 1)));
    expect(early + await drain(stream)).toBe('先看这里，再看后面。');
    expect(stream.envelope).toBe(raw);
  });

  it('finishes at response.completed without Chat DONE or waiting for EOF', async () => {
    const { stream, fetchImpl } = await open(body(events(envelope('完成。')), false));
    expect(await drain(stream)).toBe('完成。'); expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it('decodes arbitrary UTF-8 byte splits without broken Chinese or emoji', async () => {
    const bytes = encode(events(envelope('你好😀世界')));
    const source = new ReadableStream<Uint8Array>({ start(controller) {
      for (let index = 0; index < bytes.length; index += 1) controller.enqueue(bytes.slice(index, index + 1));
      controller.close();
    } });
    const { stream } = await open(source); expect(await drain(stream)).toBe('你好😀世界');
  });

  it('decodes split JSON escapes and surrogate pairs rather than exposing envelope syntax', async () => {
    const raw = '{"message":"a\\"b\\\\c\\n\\u4f60\\uD83D\\uDE00","toolCall":null}';
    const { stream } = await open(body(events(raw, 'final_answer', [...raw])));
    expect(await drain(stream)).toBe('a"b\\c\n你😀'); expect(stream.envelope).toBe(raw);
  });

  it('ignores reasoning and commentary and streams only the final answer', async () => {
    const raw = envelope('最终正文。');
    const reasoning = { id: 'reason_1', type: 'reasoning', summary: [{ type: 'summary_text', text: 'PRIVATE_REASONING' }] };
    const input: NativeEvent[] = [
      { type: 'response.created', response: response('in_progress') },
      { type: 'response.output_item.added', output_index: 0, item: { ...reasoning, summary: [] } },
      { type: 'response.output_item.done', output_index: 0, item: reasoning },
      ...itemEvents('PRIVATE_COMMENTARY', 'commentary', 1, 'comment_1'),
      ...itemEvents(raw, 'final_answer', 2, 'msg_final'),
      { type: 'response.completed', response: response('completed', [reasoning, item('PRIVATE_COMMENTARY', 'commentary', 'comment_1'), item(raw, 'final_answer', 'msg_final')]) },
    ];
    const { stream } = await open(body(input));
    expect(await drain(stream)).toBe('最终正文。'); expect(stream.envelope).toBe(raw);
  });

  it.each([undefined, null])('retains unphased %s native replies without a second inference', async (phase) => {
    const raw = envelope('兼容正文。'); const { stream, fetchImpl } = await open(body(events(raw, phase)));
    expect(await drain(stream)).toBe('兼容正文。'); expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it('prefers explicit final text instead of publishing an earlier unphased candidate', async () => {
    const earlier = envelope('不应发布的候选。'); const final = envelope('最终正文。');
    const { stream } = await open(body([
      ...itemEvents(earlier, undefined, 0, 'unphased_1'), ...itemEvents(final, 'final_answer', 1, 'final_1'),
      { type: 'response.completed', response: response('completed', [item(earlier, undefined, 'unphased_1'), item(final, 'final_answer', 'final_1')]) },
    ]));
    expect(await drain(stream)).toBe('最终正文。'); expect(stream.envelope).toBe(final);
  });

  it.each(['```json\n', '前言\n'])('recovers a same-request %s wrapper after completion', async (prefix) => {
    const raw = prefix + envelope('核对后再确认。', { name: 'transaction.create', arguments: { note: 'PRIVATE_TOOL_ARGUMENT' } })
      + (prefix.startsWith('```') ? '\n```' : '\n结束');
    const { stream, fetchImpl } = await open(body(events(raw)));
    expect(await drain(stream)).toBe('核对后再确认。'); expect(stream.envelope).toBe(raw);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['OK', '\nEnd'],
    ['核对后再确认。', '\n\n以上供你核对，确认后才会记账。'],
    ['核对后再确认。', '说明文字（紧跟对象之后）。'],
    ['正文含 } 与 \\ 引号', '\n补充说明。'],
  ])('preserves an explicit final object followed by prose in one native delta %#', async (message, sufix) => {
    const raw = envelope(message) + sufix;
    const { stream, fetchImpl } = await open(body(events(raw, 'final_answer', [raw])));
    expect(await drain(stream)).toBe(message);
    expect(stream.envelope).toBe(raw);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it('preserves an explicit final object followed by prose when the tail arrives in later deltas', async () => {
    const object = envelope('核对后再确认。');
    const raw = object + '\n说明文字\n以及第二行。';
    const fragments = [object.slice(0, 9), object.slice(9), '\n说明', '文字\n以及第', '二行。'];
    const { stream, fetchImpl } = await open(body(events(raw, 'final_answer', fragments)));
    expect(await drain(stream)).toBe('核对后再确认。');
    expect(stream.envelope).toBe(raw);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it('preserves an explicit final object whose prose tail arrives only as done text', async () => {
    const raw = envelope('仅完成文本。') + '\n结尾说明';
    const { stream, fetchImpl } = await open(body(events(raw, 'final_answer', [])));
    expect(await drain(stream)).toBe('仅完成文本。');
    expect(stream.envelope).toBe(raw);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it('streams the final object before completion and holds back its prose tail', async () => {
    let controller!: ReadableStreamDefaultController<Uint8Array>;
    const source = new ReadableStream<Uint8Array>({ start(value) { controller = value; } });
    const object = envelope('先显示正文。');
    const raw = object + '\n结尾说明';
    const full = events(raw, 'final_answer', [object, '\n结尾说明']);
    const firstDelta = full.findIndex((event) => event.type === 'response.output_text.delta');
    const { stream } = await open(source);
    controller.enqueue(encode(full.slice(0, firstDelta + 1)));
    let early = '';
    while (early.length < '先显示正文。'.length) { const next = await stream.next(); expect(next).not.toBeNull(); early += next!; }
    expect(early).toBe('先显示正文。');
    controller.enqueue(encode(full.slice(firstDelta + 1)));
    // The object message was already fully emitted; the suffix is never shown as text.
    expect(await drain(stream)).toBe('');
    expect(stream.text).toBe('先显示正文。');
    expect(stream.envelope).toBe(raw);
  });

  it.each([
    envelope('first') + '\n' + envelope('second'),
    envelope('first') + '\n```\n' + envelope('second') + '\n```',
    envelope('first') + '\n```',
    envelope('first') + '\n```json\nEnd',
    envelope('first') + '\nEnd }',
    envelope('first') + '\n{"message":"broken"',
  ])('rejects an explicit final object with a second envelope, fence or brace tail %#', async (raw) => {
    const { stream, fetchImpl } = await open(body(events(raw, 'final_answer', [raw])));
    await expect(drain(stream)).rejects.toMatchObject({ code: 'ASSISTANT_STREAM_BOUNDS' });
    // Only the already emitted object message may remain as provisional text.
    expect(stream.text).toBe('first');
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it.each(['response.failed', 'response.incomplete'])('rejects %s without parsing a terminal payload as prose', async (type) => {
    const { stream, fetchImpl } = await open(body([{ type, response: {
      ...response(type === 'response.failed' ? 'failed' : 'incomplete', [item(envelope('PRIVATE_TERMINAL_PAYLOAD'))]),
      error: { code: 'server_error', message: 'PRIVATE_UPSTREAM_ERROR' },
    } }]));
    await expect(drain(stream)).rejects.toThrow(); expect(stream.text).toBe(''); expect(stream.envelope).toBe('');
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it.each([
    '[摘要] 本月消费情况',
    '[Summary] The monthly report is ready.',
    '[摘要] 本月 [支出]',
    '[查看报告](https://example.test/report)',
    '[1](https://example.test/report)',
    '[Income, expenses](https://example.test/summary)',
    '[1,234.56 元](https://example.test/report)',
    '["报告"](https://example.test/report)',
  ])('preserves bracket-led prose across native delivery modes: %s', async (raw) => {
    const final = events(raw, 'final_answer', ['[', raw.slice(1)]);
    for (const input of [final, events(raw, null), final.slice(-1)]) {
      const { stream, fetchImpl } = await open(body(input));
      expect(await drain(stream)).toBe(raw);
      expect(stream.envelope).toBe(raw);
      expect(fetchImpl).toHaveBeenCalledTimes(1);
    }
  });

  it.each([
    '[' + envelope('nested') + ']', '  [' + envelope('nested'),
    '[1,2', '[1,,2]', '[1,2] trailing', '[[1],', '["unfinished', '["label] still open', '[摘要] {"message":"truncated',
    '[not-json]', '[1,2,]',
    '"text"', '42', 'false', 'null',
  ])('rejects arrays, malformed structures and scalars before publishing prose %#', async (raw) => {
    const { stream } = await open(body(events(raw)));
    await expect(drain(stream)).rejects.toMatchObject({ code: 'ASSISTANT_STREAM_BOUNDS' });
    expect(stream.text).toBe('');
  });

  it('retains only already decoded provisional text when the stream fails midway', async () => {
    let controller!: ReadableStreamDefaultController<Uint8Array>;
    const source = new ReadableStream<Uint8Array>({ start(value) { controller = value; } });
    const input = events(envelope('先显示。'));
    const first = input.findIndex((event) => event.type === 'response.output_text.delta');
    const { stream } = await open(source);
    controller.enqueue(encode(input.slice(0, first + 1)));
    let shown = '';
    while (shown.length < '先显示。'.length) { const next = await stream.next(); expect(next).not.toBeNull(); shown += next!; }
    expect(shown).toBe('先显示。');
    controller.enqueue(encode([{ type: 'response.failed', response: {
      ...response('failed'), error: { code: 'server_error', message: 'PRIVATE_UPSTREAM_ERROR' },
    } }]));
    await expect(drain(stream)).rejects.toThrow();
    expect(stream.text).toBe('先显示。'); expect(stream.envelope).not.toContain('PRIVATE_');
  });

  it('rejects early EOF without native completed, even after valid JSON text', async () => {
    const input = events(envelope('正文。')); await expectInvalid(input.slice(0, -1));
  });

  it.each(['item_id', 'output_index', 'content_index'] as const)('rejects mismatched %s on a native delta', async (field) => {
    const input = events(envelope('正文。'));
    const delta = input.find((event) => event.type === 'response.output_text.delta')!;
    delta[field] = field === 'item_id' ? 'unknown_item' : 7;
    await expectInvalid(input);
  });

  it.each(['response.output_text.done', 'response.output_item.done', 'response.completed'])('rejects %s text inconsistent with deltas', async (type) => {
    const input = events(envelope('原正文。')); const target = input.find((event) => event.type === type)!;
    if (type === 'response.output_text.done') target['text'] = envelope('错误正文。');
    else if (type === 'response.output_item.done') target['item'] = item(envelope('错误正文。'));
    else target['response'] = response('completed', [item(envelope('错误正文。'))]);
    await expectInvalid(input);
  });

  it('rejects an unknown phase rather than treating it as final prose', async () => {
    await expectInvalid(events(envelope('PRIVATE_UNKNOWN_PHASE'), 'unknown_phase'));
  });

  it('rejects a native refusal before creating any actionable envelope', async () => {
    await expectInvalid([
      { type: 'response.output_item.added', output_index: 0, item: { ...item(''), content: [], status: 'in_progress' } },
      { type: 'response.content_part.added', item_id: 'msg_1', output_index: 0, content_index: 0,
        part: { type: 'refusal', refusal: 'PRIVATE_REFUSAL' } },
      { type: 'response.completed', response: response('completed', [{ ...item(''), content: [{ type: 'refusal', refusal: 'PRIVATE_REFUSAL' }] }]) },
    ]);
  });

  it('rejects native function-call items instead of executing a provider-native tool', async () => {
    await expectInvalid([{ type: 'response.output_item.added', output_index: 0,
      item: { id: 'call_1', type: 'function_call', name: 'transaction.create', arguments: '{}' } }]);
  });

  it.each(['{"message":"a","message":"b","toolCall":null}', '{"message":"truncated', '[1,2]', '{"message":"","toolCall":null}'])('rejects invalid assistant envelope %#', async (raw) => {
    await expectInvalid(events(raw));
  });

  it('rejects malformed UTF-8 even inside an otherwise ignored heartbeat', async () => {
    const source = new ReadableStream<Uint8Array>({ start(controller) {
      controller.enqueue(new Uint8Array([0x3a, 0x20, 0xc3, 0x28, 0x0a]));
      controller.enqueue(encode(events(envelope('合法正文。')))); controller.close();
    } });
    await expectInvalid(source);
  });

  it('rejects an oversized completed SSE line independent of message length', async () => {
    const input = events(envelope('合法正文。'));
    (input[0]!['response'] as Record<string, unknown>)['metadata'] = { padding: 'x'.repeat(MAX_STREAM_LINE_BYTES + 1) };
    await expectInvalid(input);
  });

  it('bounds a multiline event even when every individual data line fits', async () => {
    const input = events(envelope('合法正文。'));
    (input[0]!['response'] as Record<string, unknown>)['metadata'] = Object.fromEntries(
      Array.from({ length: 1_600 }, (_, index) => [`padding${index}`, 'x'.repeat(100)]));
    const first = input.shift()!;
    const frame = `event: ${first.type}\n` + JSON.stringify(first, null, 2).split('\n').map((line) => `data: ${line}\n`).join('') + '\n';
    await expectInvalid(new ReadableStream<Uint8Array>({ start(controller) {
      controller.enqueue(encoder.encode(frame)); controller.enqueue(encode(input)); controller.close();
    } }));
  });

  it('bounds total heartbeat bytes before a valid completed response', async () => {
    const heartbeat = ': heartbeat\n';
    const oversized = encoder.encode(heartbeat.repeat(Math.ceil(MAX_STREAM_TOTAL_BYTES / heartbeat.length) + 1));
    await expectInvalid(new ReadableStream<Uint8Array>({ start(controller) {
      controller.enqueue(oversized); controller.enqueue(encode(events(envelope('合法正文。')))); controller.close();
    } }));
  });

  it('accepts a completely validated completed-only snapshot without another call', async () => {
    const raw = envelope('完整快照。');
    const { stream, fetchImpl } = await open(body([{ type: 'response.completed', response: response('completed', [item(raw)]) }]));
    expect(await drain(stream)).toBe('完整快照。'); expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['```json\n{"message":"line\nnext","toolCall":null}\n```', 'line\nnext'],
    ['```json\n{"message":"逗号修复。","toolCall":null,}\n```', '逗号修复。'],
    ['{"message":"无phase\n值保留","toolCall":null,}', '无phase\n值保留'],
  ])('repairs same-response buffered syntax without changing message values %#', async (raw, expected) => {
    const { stream, fetchImpl } = await open(body(events(raw, raw.startsWith('```') ? 'final_answer' : undefined)));
    expect(await drain(stream)).toBe(expected); expect(stream.envelope).toBe(raw);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
  });

  it.each([
    '前言 ' + envelope('first') + ' ' + envelope('second'),
    '```json\n' + envelope('first') + '\n```\n```json\n' + envelope('second') + '\n```',
    '```json\n{"message":"a","message":"b","toolCall":null,}\n```',
    '```json\n{"message":"\\uD83D\\u0041","toolCall":null,}\n```',
    '```json\n{"message":"deep","toolCall":null,"extra":' + '['.repeat(40) + 'null' + ']'.repeat(40) + ',}\n```',
  ])('never repairs multiple envelopes or invalid strict structure %#', async (raw) => {
    await expectInvalid(events(raw));
  });

  it('accepts fence markers inside a single valid JSON message string', async () => {
    const text = '字符串含 ``` 标记，仍是一个合法对象。';
    const { stream } = await open(body(events(envelope(text)))); expect(await drain(stream)).toBe(text);
  });

  it.each(['error', 'incomplete_details'])('rejects a completed response with contradictory %s', async (field) => {
    const input = events(envelope('不应完成。'));
    const final = input.at(-1)!; const completed = final['response'] as Record<string, unknown>;
    completed[field] = field === 'error' ? { code: 'server_error', message: 'PRIVATE_ERROR' } : { reason: 'max_output_tokens' };
    await expectInvalid(input);
  });

  it.each(['```json\n', '前言\n'])('keeps an inner fenced example inside the actual message (%s)', async (prefix) => {
    const text = '内层示例：\n```json\n{}\n```\n保留真正正文。';
    const raw = prefix + envelope(text) + (prefix.startsWith('```') ? '\n```' : '\n结束');
    const { stream } = await open(body(events(raw))); expect(await drain(stream)).toBe(text);
    expect(stream.envelope).toBe(raw);
  });

  it.each([
    ['same-chunk', 'data: [DO'], ['next-chunk', 'data: [DO'],
    ['same-chunk', ': heartbeat'], ['next-chunk', ': heartbeat'],
  ])('completed ends a native stream before optional partial tail %s/%s', async (chunking, tail) => {
    const complete = encode(events(envelope('正常完成。'))); const trailing = encoder.encode(tail);
    const source = new ReadableStream<Uint8Array>({ start(controller) {
      if (chunking === 'same-chunk') {
        const combined = new Uint8Array(complete.length + trailing.length);
        combined.set(complete); combined.set(trailing, complete.length); controller.enqueue(combined);
      } else { controller.enqueue(complete); controller.enqueue(trailing); }
      // The socket intentionally stays open; native completion, not EOF, ends this turn.
    } });
    const { stream } = await open(source); expect(await drain(stream)).toBe('正常完成。');
  });

  it('times out a stalled body within the configured total deadline', async () => {
    const { stream } = await open(new ReadableStream<Uint8Array>({ start() { /* Controlled stall. */ } }), 30);
    await expect(stream.next()).rejects.toMatchObject({ code: 'AI_PROVIDER_TIMEOUT' });
  });

  it('cancels a blocked native reader and the original fetch without another call', async () => {
    const { stream, opened, fetchImpl } = await open(new ReadableStream<Uint8Array>({ start() { /* Controlled stall. */ } }));
    const read = stream.next().then(() => true, () => true);
    stream.cancel(); opened.cancel(); opened.dispose();
    expect(await read).toBe(true); expect(fetchImpl.mock.calls[0]?.[1]?.signal?.aborted).toBe(true);
    expect(fetchImpl).toHaveBeenCalledTimes(1); expect(await stream.next()).toBeNull();
  });
});
