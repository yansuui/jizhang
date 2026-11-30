/** Request-local image validation. Only the returned metadata may enter persistence. */
import { createHash } from 'node:crypto';
import { AssistantValidationError, normalizeAssistantAttachment, type AssistantImageMetadata } from './assistant-types.js';

export function parseAssistantImage(input: Record<string, unknown>, bytes: Uint8Array): { metadata: AssistantImageMetadata; bytes: Uint8Array } {
  if (Object.keys(input).some((key) => !['kind', 'source', 'contentType', 'fileName', 'fileBase64'].includes(key))) throw new AssistantValidationError('图片附件字段无效。');
  const metadata = normalizeAssistantAttachment({ kind: 'image', source: input['source'] ?? 'auto', fileName: input['fileName'], contentType: input['contentType'], sizeBytes: bytes.byteLength, sha256: createHash('sha256').update(bytes).digest('hex') });
  if (metadata.kind !== 'image') throw new AssistantValidationError('图片附件类型无效。');
  const buffer = Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let valid = false;
  if (metadata.contentType === 'image/jpeg') valid = buffer.length >= 4 && buffer[0] === 0xff && buffer[1] === 0xd8 && buffer[2] === 0xff && buffer.at(-2) === 0xff && buffer.at(-1) === 0xd9;
  else if (metadata.contentType === 'image/png') valid = buffer.length >= 24 && buffer.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10])) && buffer.toString('ascii', 12, 16) === 'IHDR' && buffer.readUInt32BE(16) > 0 && buffer.readUInt32BE(20) > 0;
  else if (buffer.length >= 16 && buffer.toString('ascii', 4, 8) === 'ftyp') {
    const boxSize = buffer.readUInt32BE(0);
    if (boxSize >= 16 && boxSize <= buffer.length && boxSize % 4 === 0) {
      const brands = [buffer.toString('ascii', 8, 12)];
      for (let offset = 16; offset < boxSize; offset += 4) brands.push(buffer.toString('ascii', offset, offset + 4));
      const allowed = metadata.contentType === 'image/heic' ? ['heic', 'heix', 'hevc', 'hevx'] : ['mif1', 'msf1', 'heic', 'heix', 'hevc', 'hevx'];
      valid = !brands.some((brand) => brand === 'avif' || brand === 'avis') && brands.some((brand) => allowed.includes(brand));
    }
  }
  if (!valid) throw new AssistantValidationError('图片内容与声明的类型不匹配，请重新选择 JPEG、PNG、HEIC 或 HEIF 图片。');
  return { metadata, bytes };
}
