import { AiProviderError } from './ai-types.js';
import {
  AssistantStreamError,
  MAX_PROVIDER_ENVELOPE_BYTES,
  MAX_PROVIDER_MESSAGE_CHARS,
} from './assistant-stream-types.js';
import { AssistantMessageJsonTokenizer } from './assistant-stream-tokenizer.js';
import {
  extractBalancedObject,
  recoverProviderEnvelope,
  repairJsonSyntax,
} from './assistant-envelope-recovery.js';

const INVALID_ENVELOPE = 'AI 返回内容无法识别，本次生成未产生结果。';
type Phase = 'commentary' | 'final_answer' | null;
type JsonRecord = Record<string, unknown>;
interface TextPart {
  text: string;
  seenText: boolean;
  textDone: boolean;
  done: boolean;
}
interface OutputItem {
  readonly id: string;
  readonly kind: 'message' | 'reasoning';
  phase: Phase;
  done: boolean;
  readonly parts: Map<number, TextPart>;
}
const REASONING_EVENTS = new Set([
  'response.reasoning_summary_part.added', 'response.reasoning_summary_part.done',
  'response.reasoning_summary_text.delta', 'response.reasoning_summary_text.done',
  'response.reasoning_text.delta', 'response.reasoning_text.done',
]);

function invalid(): never {
  throw new AssistantStreamError('ASSISTANT_STREAM_BOUNDS', INVALID_ENVELOPE);
}
function record(value: unknown): JsonRecord {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return invalid();
  return value as JsonRecord;
}
function index(value: unknown): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) return invalid();
  return value;
}
function identifier(value: unknown): string {
  if (typeof value !== 'string' || value === '') return invalid();
  return value;
}
function phase(value: unknown): Phase {
  if (value === undefined || value === null) return null;
  if (value === 'commentary' || value === 'final_answer') return value;
  return invalid();
}
function textBlock(value: unknown): string {
  const block = record(value);
  if (block['type'] !== 'output_text' || typeof block['text'] !== 'string') return invalid();
  return block['text'];
}

/**
 * Same-response wrapper recovery, with the existing strict scanner still checking the
 * selected JSON's duplicate keys, nesting, escapes and surrogate pairs before emission.
 * Buffered complete() keeps its separate syntax-repair contract; streaming does not use
 * JSON.stringify to erase duplicate keys from a malformed object.
 */
function checkedContent(candidate: string): string {
  const fixed = repairJsonSyntax(candidate);
  if (Buffer.byteLength(fixed, 'utf8') > MAX_PROVIDER_ENVELOPE_BYTES) {
    throw new AssistantStreamError('ASSISTANT_STREAM_BOUNDS', 'AI 返回内容超出大小上限，本次生成未产生结果。');
  }
  const tokenizer = new AssistantMessageJsonTokenizer({ maxMessageChars: MAX_PROVIDER_MESSAGE_CHARS });
  tokenizer.push(fixed);
  tokenizer.finish();
  return fixed;
}

function recoveredContent(raw: string): string {
  // A whole JSON value is authoritative. In particular, do not select an object
  // from an array or mistake Markdown markers inside a valid JSON string for a fence.
  let whole: { readonly value: unknown } | undefined;
  try { whole = { value: JSON.parse(repairJsonSyntax(raw)) as unknown }; } catch { /* Try one wrapper below. */ }
  if (whole !== undefined) {
    record(whole.value);
    return checkedContent(raw);
  }
  const candidate = extractBalancedObject(raw);
  if (candidate !== null) {
    // Never select an inner object from a malformed or truncated array.
    if (raw.trimStart().startsWith('[')) return invalid();
    const start = raw.indexOf(candidate);
    const before = raw.slice(0, start);
    const after = raw.slice(start + candidate.length);
    if (/[{}]/u.test(before + after)) return invalid();
    // Fence markers are counted only OUTSIDE the JSON object, never inside strings.
    const opening = (before.match(/```/gu) ?? []).length;
    const closing = (after.match(/```/gu) ?? []).length;
    if (opening !== 0 || closing !== 0) {
      if (opening !== 1 || closing !== 1) return invalid();
      const tag = before.slice(before.indexOf('```') + 3).trim();
      if ((tag !== '' && !/^json$/iu.test(tag)) || after.slice(0, after.indexOf('```')).trim() !== '') return invalid();
    }
    // Run the existing recovery on the uniquely selected object. Giving it the
    // whole wrapper could prioritize a fence quoted inside the message value.
    if (recoverProviderEnvelope(candidate)?.object === undefined) return invalid();
    return checkedContent(candidate);
  }
  if (/[{}]/u.test(raw)) return invalid();
  const fences = (raw.match(/```/gu) ?? []).length;
  if (fences !== 0 && (fences !== 2 || !/^```[ \t]*(?:json)?[ \t]*\r?\n?[\s\S]*```$/iu.test(raw.trim()))) return invalid();
  const recovered = recoverProviderEnvelope(raw);
  if (recovered?.text === undefined) return invalid();
  return checkedContent(JSON.stringify({ message: recovered.text, toolCall: null, clarification: null }));
}

/**
 * Pure semantic adapter for native Responses SSE events. The Provider owns the bounded
 * SSE/UTF-8 reader and the shared message tokenizer; this class owns only item/part
 * identity, final-phase selection and native completion consistency. Reasoning and
 * commentary are never fed to the message tokenizer. Unphased or wrapped output waits
 * for the same response's completed event, not a second inference or fake typing.
 * An explicit final answer that starts with one JSON object streams that object at once;
 * explanatory prose after its closing brace is held back and judged at completion by
 * the same single-envelope recovery rules as the buffered path.
 */
export class AiResponsesStreamAdapter {
  private readonly items = new Map<number, OutputItem>();
  private readonly itemIds = new Map<string, number>();
  private responseId: string | undefined;
  private textBytes = 0;
  private finished = false;
  private completing = false;
  private selectedEnvelope: string | undefined;
  private emittedRaw = '';
  private preamble = '';
  private delivery: 'undecided' | 'json' | 'buffered' = 'undecided';
  private lastPosition: readonly [number, number] | undefined;
  /** Stream-side balance scan of the first top-level object in `json` delivery. */
  private jsonScan: 'idle' | 'object' | 'closed' | 'sufix' = 'idle';
  private jsonDepth = 0;
  private jsonInString = false;
  private jsonEscaped = false;
  /** Exact characters of the first balanced object, handed to the strict tokenizer. */
  private jsonObject = '';

  constructor(private readonly onContent: (content: string) => void) {}

  get completed(): boolean { return this.finished; }
  get envelope(): string {
    return this.selectedEnvelope ?? this.selectedText(true);
  }

  accept(payload: JsonRecord, eventName: string): void {
    if (this.finished) return invalid();
    const type = payload['type'] ?? eventName;
    if (typeof type !== 'string' || type === '' ||
        (eventName !== '' && eventName !== 'message' && eventName !== type)) return invalid();
    // Never parse a failed response's output as prose. Earlier valid deltas remain
    // provisional under the existing generation contract; this failure is not an answer.
    if (type === 'error' || type === 'response.failed' || type === 'response.incomplete' ||
        type.startsWith('response.refusal.') || payload['error'] != null) throw new AiProviderError();
    if (type === 'response.created' || type === 'response.in_progress' || type === 'response.queued') {
      const response = record(payload['response']);
      this.checkResponseIdentity(response);
      if (response['status'] !== undefined && !['queued', 'in_progress'].includes(String(response['status']))) return invalid();
      return;
    }
    if (type === 'response.output_item.added') {
      this.addItem(index(payload['output_index']), payload['item']);
      return;
    }
    if (type === 'response.output_item.done') {
      const outputIndex = index(payload['output_index']);
      this.finalItem(outputIndex, payload['item']);
      return;
    }
    if (type === 'response.content_part.added') {
      const [outputIndex, item] = this.eventItem(payload);
      if (item.kind !== 'message' || item.done) return invalid();
      const contentIndex = index(payload['content_index']);
      const initial = textBlock(payload['part']);
      const existing = item.parts.get(contentIndex);
      if (existing !== undefined) {
        if (existing.seenText || existing.done || existing.text !== initial) return invalid();
      } else {
        const part = this.part(item, contentIndex);
        if (initial !== '') this.append(outputIndex, item, contentIndex, part, initial);
      }
      return;
    }
    if (type === 'response.output_text.delta') {
      const [outputIndex, item] = this.eventItem(payload);
      if (item.kind !== 'message' || item.done || typeof payload['delta'] !== 'string') return invalid();
      const contentIndex = index(payload['content_index']);
      const part = this.part(item, contentIndex);
      if (part.textDone || part.done) return invalid();
      part.seenText = true;
      this.append(outputIndex, item, contentIndex, part, payload['delta']);
      return;
    }
    if (type === 'response.output_text.done') {
      const [outputIndex, item] = this.eventItem(payload);
      if (item.kind !== 'message' || item.done || typeof payload['text'] !== 'string') return invalid();
      const contentIndex = index(payload['content_index']);
      const part = this.part(item, contentIndex);
      this.reconcileText(outputIndex, item, contentIndex, part, payload['text']);
      if (part.textDone || part.done) return invalid();
      part.textDone = true;
      return;
    }
    if (type === 'response.content_part.done') {
      const [outputIndex, item] = this.eventItem(payload);
      if (item.kind !== 'message' || item.done) return invalid();
      const contentIndex = index(payload['content_index']);
      const part = this.part(item, contentIndex);
      if (part.done) return invalid();
      this.reconcileText(outputIndex, item, contentIndex, part, textBlock(payload['part']));
      part.done = true;
      return;
    }
    if (REASONING_EVENTS.has(type)) {
      const [, item] = this.eventItem(payload);
      if (item.kind !== 'reasoning') return invalid();
      return;
    }
    if (type === 'response.completed') {
      this.complete(payload['response']);
      return;
    }
    return invalid();
  }

  finish(): void {
    if (!this.finished) return invalid();
  }

  private checkResponseIdentity(response: JsonRecord): void {
    if (response['id'] === undefined) return;
    const id = identifier(response['id']);
    if (this.responseId !== undefined && this.responseId !== id) return invalid();
    this.responseId = id;
  }

  private addItem(outputIndex: number, value: unknown): OutputItem {
    const raw = record(value);
    const id = identifier(raw['id']);
    const kind = raw['type'];
    if (kind !== 'message' && kind !== 'reasoning') return invalid();
    const itemPhase = kind === 'message' ? phase(raw['phase']) : null;
    if (kind === 'message' && (raw['role'] !== 'assistant' ||
        (raw['status'] !== undefined && raw['status'] !== 'in_progress' && raw['status'] !== 'completed'))) return invalid();
    const existing = this.items.get(outputIndex);
    if (existing !== undefined) {
      if (existing.id !== id || existing.kind !== kind || existing.done) return invalid();
      this.mergePhase(existing, itemPhase);
      return existing;
    }
    if (this.itemIds.has(id)) return invalid();
    const item: OutputItem = { id, kind, phase: itemPhase, done: false, parts: new Map() };
    this.items.set(outputIndex, item);
    this.itemIds.set(id, outputIndex);
    if (kind === 'message' && raw['content'] !== undefined) {
      if (!Array.isArray(raw['content'])) return invalid();
      for (const [contentIndex, block] of raw['content'].entries()) {
        const initial = textBlock(block);
        const part = this.part(item, contentIndex);
        if (initial !== '') this.append(outputIndex, item, contentIndex, part, initial);
      }
    }
    return item;
  }

  private mergePhase(item: OutputItem, next: Phase): void {
    if (next === null) return; // Some native gateways omit phase in final snapshots.
    if (item.phase !== null && item.phase !== next) return invalid();
    item.phase = next;
  }

  private finalItem(outputIndex: number, value: unknown): OutputItem {
    const raw = record(value);
    let item = this.items.get(outputIndex);
    if (item === undefined) {
      // A completed-only compatible stream still uses this one native response. Do not
      // invent missing tails for a part that already had deltas.
      item = this.addItem(outputIndex, { ...raw, content: [] });
    }
    if (identifier(raw['id']) !== item.id || raw['type'] !== item.kind) return invalid();
    if (item.kind === 'message') {
      if (raw['role'] !== 'assistant' || (raw['status'] !== undefined && raw['status'] !== 'completed') ||
          !Array.isArray(raw['content'])) return invalid();
      this.mergePhase(item, phase(raw['phase']));
      for (const contentIndex of item.parts.keys()) {
        if (contentIndex >= raw['content'].length) return invalid();
      }
      for (const [contentIndex, block] of raw['content'].entries()) {
        this.reconcileText(outputIndex, item, contentIndex, this.part(item, contentIndex), textBlock(block));
      }
    }
    item.done = true;
    return item;
  }

  private eventItem(payload: JsonRecord): readonly [number, OutputItem] {
    const outputIndex = index(payload['output_index']);
    const item = this.items.get(outputIndex);
    if (item === undefined || identifier(payload['item_id']) !== item.id) return invalid();
    return [outputIndex, item];
  }

  private part(item: OutputItem, contentIndex: number): TextPart {
    let part = item.parts.get(contentIndex);
    if (part === undefined) {
      part = { text: '', seenText: false, textDone: false, done: false };
      item.parts.set(contentIndex, part);
    }
    return part;
  }

  private reconcileText(outputIndex: number, item: OutputItem, contentIndex: number, part: TextPart, text: string): void {
    if (part.seenText) {
      if (part.text !== text) return invalid();
    } else {
      this.append(outputIndex, item, contentIndex, part, text);
      part.seenText = true;
    }
  }

  private append(outputIndex: number, item: OutputItem, contentIndex: number, part: TextPart, text: string): void {
    this.textBytes += Buffer.byteLength(text, 'utf8');
    if (this.textBytes > MAX_PROVIDER_ENVELOPE_BYTES) {
      throw new AssistantStreamError('ASSISTANT_STREAM_BOUNDS', 'AI 返回内容超出大小上限，本次生成未产生结果。');
    }
    part.text += text;
    if (text !== '') part.seenText = true;
    if (this.completing || item.phase !== 'final_answer' || text === '') return;
    const previous = this.lastPosition;
    if (previous !== undefined && (outputIndex < previous[0] ||
        (outputIndex === previous[0] && contentIndex < previous[1]))) return invalid();
    this.lastPosition = [outputIndex, contentIndex];
    this.emittedRaw += text;
    if (this.delivery === 'buffered') return;
    if (this.delivery === 'json') {
      this.streamJson(text);
      return;
    }
    this.preamble += text;
    const first = this.preamble.replace(/^[ \t\r\n]*/u, '')[0];
    if (first === undefined) return;
    this.delivery = first === '{' ? 'json' : 'buffered';
    if (this.delivery === 'json') {
      const pramble = this.preamble;
      this.preamble = '';
      this.streamJson(pramble);
    }
  }

  /**
   * Feeds the strict message tokenizer only what belongs to the first top-level object:
   * the object itself plus trailing JSON whilespace. The first non-whilespace character
   * after its closing brace starts a prose tail, which is held back for completion instead
   * of reaching the tokenizer (where it would be rejected as malformed JSON). A wrapper
   * with a leading explanation never comes here; it is buffered and recovered as a whole.
   */
  private streamJson(chunk: string): void {
    let forward = '';
    for (let index = 0; index < chunk.length; index += 1) {
      if (this.jsonScan === 'sufix') break;
      const character = chunk[index] as string;
      if (this.jsonScan === 'closed') {
        if (character === ' ' || character === '\t' || character === '\n' || character === '\r') {
          forward += character;
          continue;
        }
        this.jsonScan = 'sufix';
        break;
      }
      forward += character;
      if (this.jsonScan === 'idle') {
        // Leading whilespace before the opening brace; the delivery decision guarantees '{'.
        if (character === '{') {
          this.jsonScan = 'object';
          this.jsonDepth = 1;
          this.jsonObject += character;
        }
        continue;
      }
      this.jsonObject += character;
      if (this.jsonInString) {
        if (this.jsonEscaped) this.jsonEscaped = false;
        else if (character === '\\') this.jsonEscaped = true;
        else if (character === '"') this.jsonInString = false;
      } else if (character === '"') this.jsonInString = true;
      else if (character === '{') this.jsonDepth += 1;
      else if (character === '}') {
        this.jsonDepth -= 1;
        if (this.jsonDepth === 0) this.jsonScan = 'closed';
      }
    }
    if (forward !== '') this.onContent(forward);
  }

  private selectedText(explicitOnly: boolean): string {
    const ordered = [...this.items.entries()].sort(([a], [b]) => a - b).map(([, item]) => item);
    const explicit = ordered.some((item) => item.kind === 'message' && item.phase === 'final_answer');
    return ordered.filter((item) => item.kind === 'message' &&
      (explicit ? item.phase === 'final_answer' : !explicitOnly && item.phase === null))
      .flatMap((item) => [...item.parts.entries()].sort(([a], [b]) => a - b).map(([, part]) => part.text)).join('');
  }

  private complete(value: unknown): void {
    const response = record(value);
    this.checkResponseIdentity(response);
    if (response['status'] !== 'completed' || response['error'] != null ||
        response['incomplete_details'] != null || !Array.isArray(response['output'])) return invalid();
    for (const outputIndex of this.items.keys()) {
      if (outputIndex >= response['output'].length) return invalid();
    }
    this.completing = true;
    try {
      for (const [outputIndex, item] of response['output'].entries()) this.finalItem(outputIndex, item);
    } finally {
      this.completing = false;
    }
    const selected = this.selectedText(false);
    if (selected.trim() === '') return invalid();
    this.selectedEnvelope = selected;
    if (this.delivery === 'json') {
      if (this.emittedRaw !== selected) return invalid();
      if (this.jsonScan === 'sufix') {
        // A single strict object followed by prose: the tokenizer already received only the
        // object, so the tail is judged here by the same single-envelope recovery rules as
        // the buffered path. The recovered object must be exactly what was streamed; no
        // repair may rewrite an object whose message text is already public.
        if (recoveredContent(selected) !== this.jsonObject) return invalid();
      }
    } else {
      this.onContent(recoveredContent(selected));
    }
    this.finished = true;
  }
}
