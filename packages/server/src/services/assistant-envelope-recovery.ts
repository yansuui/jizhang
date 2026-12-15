/**
 * Tolerant recovery of a provider's JSON envelope.
 *
 * Chat Completions is asked for `response_format: {type: "json_object"}`, but a model (or the
 * gateway in front of it) can still wrap the object in a Markdown fence, prepend a sentence
 * of prose, or emit the object inside a larger text block. The strict incremental tokenizer
 * fails at the very first unexpected character, so before this module existed one such
 * reply threw away the whole generation — the user saw "本次回复未能完成" and the tool call
 * the model had already decided on was lost.
 *
 * Recovery is deliberately narrow and safe:
 *   * only the *shape* of the envelope is repaired; no field is invented or reinterpreted;
 *   * the last `JSON.parse` for an object still goes through the normal
 *     `normalizeAssistantProviderTurn` validation, so an object without a `message` string
 *     is still rejected;
 *   * plain prose is only accepted when it is the entire reply and carries no braces, so a
 *     half-written object can never be presented to the user as an answer.
 *
 * This module performs no I/O and holds no state, which keeps it cheap to unit-test.
 */

/** Fence markers a model may use around a JSON payload. */
const FENCE_PATTERN = /```[ \t]*(?:json|JSON)?[ \t]*\r?\n?([\s\S]*?)```/;

export interface RecoveredEnvelope {
  /** The parsed object, when the reply could be read as one. */
  readonly object?: unknown;
  /** Plain-text reply, when the model answered without any JSON object at all. */
  readonly text?: string;
  /** True when recovery had to strip a fence or surrounding prose. */
  readonly repaired: boolean;
}

/** Removes one surrounding Markdown fence, keeping the inner text verbatim. */
export function stripEnvelopeFence(text: string): string {
  const match = FENCE_PATTERN.exec(text);
  if (match === null || match[1] === undefined) return text;
  const inner = match[1].trim();
  return inner === '' ? text : inner;
}

/**
 * Extracts the outermost balanced `{...}` region from `text`.
 *
 * String literals and escapes are tracked so a `}` inside a quoted value cannot close the
 * object early. Returns null when the braces never balance (a truncated reply).
 */
export function extractBalancedObject(text: string): string | null {
  const start = text.indexOf('{');
  if (start === -1) return null;
  let depth = 0;
  let inString = false;
  let escaped = false;
  for (let index = start; index < text.length; index += 1) {
    const character = text[index];
    if (inString) {
      if (escaped) escaped = false;
      else if (character === '\\') escaped = true;
      else if (character === '"') inString = false;
      continue;
    }
    if (character === '"') { inString = true; continue; }
    if (character === '{') depth += 1;
    else if (character === '}') {
      depth -= 1;
      if (depth === 0) return text.slice(start, index + 1);
    }
  }
  return null;
}

function parseJsonObject(text: string): unknown | undefined {
  try {
    const parsed = JSON.parse(text) as unknown;
    return typeof parsed === 'object' && parsed !== null && !Array.isArray(parsed) ? parsed : undefined;
  } catch {
    return undefined;
  }
}

const JSON_WHITESPACE = ' \t\r\n';

/**
 * Repairs only JSON-syntax accidents that do not change any value: raw control characters
 * inside a string become their escapes, and a comma directly before `}` or `]` is dropped.
 * Models routinely emit a literal newline inside `message` or a trailing comma, which
 * `JSON.parse` rejects even though the intended object is unambiguous.
 */
export function repairJsonSyntax(text: string): string {
  let output = '';
  let inString = false;
  let escaped = false;
  for (let index = 0; index < text.length; index += 1) {
    const character = text[index] as string;
    if (inString) {
      if (escaped) {
        output += character;
        escaped = false;
        continue;
      }
      if (character === '\\') {
        output += character;
        escaped = true;
        continue;
      }
      if (character === '"') {
        output += character;
        inString = false;
        continue;
      }
      const code = text.charCodeAt(index);
      if (code < 0x20) {
        if (character === '\n') output += '\\n';
        else if (character === '\r') output += '\\r';
        else if (character === '\t') output += '\\t';
        else output += '\\u' + code.toString(16).padStart(4, '0');
        continue;
      }
      output += character;
      continue;
    }
    if (character === '"') {
      inString = true;
      output += character;
      continue;
    }
    if (character === ',') {
      let next = index + 1;
      while (next < text.length && JSON_WHITESPACE.includes(text[next] as string)) next += 1;
      if (text[next] === '}' || text[next] === ']') continue;
    }
    output += character;
  }
  return output;
}

function parseObject(candidate: string): { readonly value: unknown; readonly repaired: boolean } | undefined {
  const trimmed = candidate.trim();
  if (trimmed === '' || trimmed[0] !== '{') return undefined;
  const direct = parseJsonObject(trimmed);
  if (direct !== undefined) return { value: direct, repaired: false };
  const fixed = repairJsonSyntax(trimmed);
  if (fixed === trimmed) return undefined;
  const repaired = parseJsonObject(fixed);
  return repaired === undefined ? undefined : { value: repaired, repaired: true };
}

/**
 * Buffered replies have no provisional prose to recover. Accept one whole object or
 * one surrounding fence, reusing syntax repair without selecting an object from prose,
 * multiple replies or a truncated payload. Semantic/tool validation remains the caller's.
 */
export function recoverBufferedProviderObject(raw: string): unknown | undefined {
  const direct = parseObject(raw);
  if (direct !== undefined) return direct.value;
  const fence = /^```[ \t]*(?:json)?[ \t]*\r?\n?([\s\S]*?)```$/i.exec(raw.trim());
  return fence?.[1] === undefined ? undefined : parseObject(fence[1])?.value;
}

/**
 * True when `text` parses as JSON but is not an object (`[1,2]`, `"text"`, `42`, `true`).
 *
 * Such a reply must not be shown as prose: the model was asked for an object, so a bare JSON
 * array or scalar is a protocol failure and displaying it would misrepresent the answer.
 * Incomplete arrays also fail closed. A heading or link followed by text can end in
 * another bracket, so inspect the first label rather than just the final character.
 */
function looksLikeJsonValue(text: string): boolean {
  const first = text[0];
  if (first === undefined) return false;
  if (first !== '[' && first !== '"' && first !== '-' && !(first >= '0' && first <= '9') &&
      first !== 't' && first !== 'f' && first !== 'n') return false;
  try {
    JSON.parse(text);
    return true;
  } catch {
    if (first !== '[') return false;
    const end = text.indexOf(']');
    if (end < 0 || end === text.length - 1) return true;
    // Inline link labels can include quoted text or formatted amounts like 1,234.56.
    if (/^\([^\r\n)]+\)/u.test(text.slice(end + 1))) return false;
    const label = text.slice(1, end).trim();
    return label === '' || /^[[",]/u.test(label) || /^(?:-?\d[\d.eE+-]*|true|false|null)\s*,/u.test(label);
  }
}

/**
 * Recovers an envelope from raw provider text.
 *
 * Order of attempts, cheapest and safest first:
 *   1. the text exactly as received;
 *   2. the text with one Markdown fence removed;
 *   3. the outermost balanced object inside the text (prose before/after it);
 *   4. plain prose, only when the reply contains no braces at all.
 *
 * Returns `null` when nothing usable was found; the caller then keeps its existing
 * malformed-envelope behaviour rather than inventing a reply.
 */
export function recoverProviderEnvelope(raw: string): RecoveredEnvelope | null {
  const direct = parseObject(raw);
  if (direct !== undefined) return { object: direct.value, repaired: direct.repaired };

  const unfenced = stripEnvelopeFence(raw);
  const fromFence = unfenced !== raw ? parseObject(unfenced) : undefined;
  if (fromFence !== undefined) return { object: fromFence.value, repaired: true };

  for (const candidate of unfenced === raw ? [raw] : [unfenced, raw]) {
    const balanced = extractBalancedObject(candidate);
    const fromSlice = balanced === null ? undefined : parseObject(balanced);
    if (fromSlice !== undefined) return { object: fromSlice.value, repaired: true };
  }

  // Plain prose: a reply with no braces at all cannot be a truncated object, so it is safe
  // to surface as the answer. Anything containing `{` or `}` is treated as a broken
  // envelope instead, because presenting half an object as prose would mislead the user.
  // A reply that merely *looks* like JSON (`[...]`, `"..."`, numbers) is also refused: the
  // model was asked for an object, so a different JSON shape is a protocol failure, not an
  // answer.
  const prose = unfenced.trim();
  if (prose !== '' && !/[{}]/.test(prose) && !looksLikeJsonValue(prose)) return { text: prose, repaired: true };
  return null;
}
