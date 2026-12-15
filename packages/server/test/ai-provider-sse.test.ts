import { describe, expect, it } from 'vitest';
import { AiProviderStream } from '../src/services/ai-provider-service.js';
import { MAX_STREAM_LINE_BYTES } from '../src/services/assistant-stream-types.js';

const native = 'output_text';
const chat = 'choices[0].message.content';
const message = '本月支出😀';
const content = JSON.stringify({ message, toolCall: null, clarification: null });
const completed = JSON.stringify({
  type: 'response.completed',
  response: { status: 'completed', output: [{
    id: 'msg_1', type: 'message', role: 'assistant', content: [{ type: 'output_text', text: content }],
  }] },
});
const delta = JSON.stringify({ choices: [{ delta: { content } }] });
const stop = JSON.stringify({ choices: [{ delta: {}, finish_reason: 'stop' }] });

async function read(contentPath: string, chunks: (string | Uint8Array)[], keepOpen = false): Promise<string> {
  const source = new ReadableStream<Uint8Array>({ start(controller) {
    for (const chunk of chunks) controller.enqueue(typeof chunk === 'string' ? Buffer.from(chunk) : chunk);
    if (!keepOpen) controller.close();
  } });
  const stream = new AiProviderStream(source.getReader(), {
    step: 0, contentPath, streamTotalTimeoutMs: 1_000, onDone: () => undefined, onError: () => undefined,
  });
  try {
    let text = '';
    for (;;) {
      const next = await stream.next();
      if (next === null) return text;
      text += next;
    }
  } finally { stream.cancel(); }
}

describe('provider SSE line endings', () => {
  it.each(['\n', '\r\n', '\r'])('dispatches native completion without waiting for EOF (%j)', async (eol) => {
    const frame = ['event: response.completed', 'data: ' + completed, '', ''].join(eol);
    expect(await read(native, [frame], true)).toBe(message);
  });

  it('stops decoding at a CR-only native completion before an invalid UTF-8 tail', async () => {
    const bytes = Buffer.concat([Buffer.from('data: ' + completed + '\r\r'), Buffer.from([0xff])]);
    expect(await read(native, [bytes])).toBe(message);
  });

  it.each([[native, completed], [chat, delta]])('preserves multiline %s data across split CRLF and UTF-8', async (path, payload) => {
    // Two data fields form one JSON object. An extra blank line would dispatch just the opening brace.
    const frame = 'data: {\r\ndata: ' + payload.slice(1) + '\r\n\r\n';
    const tail = path === chat ? 'data: ' + stop + '\r\n\r\ndata: [DONE]\r\n\r\n' : '';
    const chunks = Array.from(Buffer.from(frame + tail), (byte) => Uint8Array.of(byte));
    expect(await read(path, chunks)).toBe(message);
  });

  it('handles CR-only Chat events including stop and DONE', async () => {
    const frame = [delta, stop, '[DONE]'].map((value) => 'data: ' + value + '\r\r').join('');
    expect(await read(chat, [frame])).toBe(message);
  });

  it.each(['data: [DONE]\r\r', 'data: ' + stop + '\r\r'])('still requires both Chat finish signals %#', async (tail) => {
    await expect(read(chat, ['data: ' + delta + '\r\r' + tail])).rejects.toMatchObject({ code: 'ASSISTANT_STREAM_BOUNDS' });
  });

  it('does not dispatch a native event missing its terminating blank line', async () => {
    await expect(read(native, ['data: ' + completed + '\r'])).rejects.toMatchObject({ code: 'AI_RESPONSE_INVALID' });
  });

  it('counts only line content against the line limit across a split CRLF', async () => {
    const comment = ':' + 'x'.repeat(MAX_STREAM_LINE_BYTES - 1);
    const tail = '\ndata: ' + completed + '\r\r';
    expect(await read(native, [comment + '\r', tail])).toBe(message);
    await expect(read(native, [comment + 'x\r', tail])).rejects.toMatchObject({ code: 'ASSISTANT_STREAM_BOUNDS' });
  });
});
