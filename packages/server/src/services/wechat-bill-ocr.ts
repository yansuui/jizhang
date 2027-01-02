import { TYPE_EXPENSE, TYPE_INCOME } from '@jizhang/shared';
import type { AiBillOcrSourceHint } from './ai-types.js';

/** Only facts visible in a single list row or payment message. No account inference. */
export interface WechatBillRow {
  readonly type: 0 | 1 | null;
  readonly amountCents: number;
  readonly note: string;
  readonly date: string | null;
  readonly method?: string;
  readonly isRefundCandidate: boolean;
}

const LIST_HEADER = /^(?:(?:微信支付|微信|全部|我的)?账单(?!详情)|收支明细|零钱明细|全部交易类型|交易记录)/;
const VOUCHER = /^(?:微信)?(?:支付凭证|付款凭证|收款凭证|支付通知|商户消费|支付成功|付款成功|收款成功|交易成功|扫码付款)(?=$|[ :¥])/;
const SPECIAL_MESSAGE = /^(?:微信)?(?:退款凭证|退款到账通知|转账凭证|转账通知)/;
const SUMMARY = /^(?:本月|\d{1,2}月 *|今日|今天|本周|总|累计|全部)?(?:支出|收入)|合计|汇总|总计|结余|余额|额度|笔数|优惠|抵扣|立减|积分|原价|订单金额|商品金额/;
const EXCLUDED = /转账|提现|零钱充值|信用卡还款|零钱通(?:转入|转出)|理财(?:申购|赎回)|工资发放|交易关闭|交易失败|支付失败|付款失败|待支付|待付款|已取消|已撤销/;
const REFUND_STATUS = /已(?:全额|部分|申请)?退款|退款(?:中|金额|成功|到账|凭证|详情)/;
const MONEY = /^(?:¥ *)?(\d{1,3}(?:,\d{3})+|\d{1,14})(?: *\. *(\d{1,2}))? *元?$/;
const LIST_MONEY = /(?:¥ *)?([+-]) *((?:¥ *)?(?:\d{1,3}(?:,\d{3})+|\d{1,14}) *\. *\d{1,2} *元?)$/;
const UNSIGNED_COLUMN = / ((?:¥ *)?(?:\d{1,3}(?:,\d{3})+|\d{1,14}) *\. *\d{2} *元?)$/;
const WHEN = /^(?:(今天|昨天|前天)|(?:(\d{4})[年/.-])?(\d{1,2})[月/.-](\d{1,2})日?)(?:[ T]*(\d{1,2}:\d{2}(?::\d{2})?))?$/;

interface OcrLine {
  readonly text: string;
  /** List content without a method or status beside the transaction time. */
  readonly caption: string;
}

function normalizeLine(line: string): OcrLine {
  const columns = line.split('|').map((part) => part.trim().replace(/[ \t]+/g, ' ')
    .replace(/(?<=\p{Script=Han}) (?=\p{Script=Han})/gu, '')).filter(Boolean);
  const text = columns.join(' ');
  // Only collapse column gaps inside a recognized heading. Keep the boundary
  // between field labels and values, and between merchants and amounts.
  const heading = text.replace(/(?<=\p{Script=Han}) (?=\p{Script=Han})/gu, '');
  const isHeading = heading === '微信支付' || LIST_HEADER.test(heading) ||
    VOUCHER.test(heading) || SPECIAL_MESSAGE.test(heading);
  // The date and clock may themselves occupy two columns. Drop only a
  // trailing label, never the clock or a right-aligned transaction amount.
  const prefix = columns.slice(0, -1).join(' ');
  const last = columns.at(-1) ?? '';
  const hasDetail = WHEN.test(prefix) && /^\p{L}/u.test(last) && !WHEN.test(last);
  return {
    text: isHeading ? heading : text,
    caption: hasDetail ? prefix : text,
  };
}

function cents(value: string): number | null {
  const parts = MONEY.exec(value);
  if (!parts) return null;
  const result = Number(parts[1]!.replaceAll(',', '') + (parts[2] ?? '').padEnd(2, '0'));
  return Number.isSafeInteger(result) && result > 0 ? result : null;
}

// Use calendar labels, not elapsed hours in the server's local time zone. The main
// parser still checks the resulting wall time, invalid dates and the future bound.
function dateLabel(value: string, today: string, header?: { year: string; month: number }): string | null {
  const match = WHEN.exec(value.trim().replace(/ *([年月日:]) */g, '$1'));
  if (!match) return null;
  let day: string;
  if (match[1]) {
    const offset = ['今天', '昨天', '前天'].indexOf(match[1]);
    day = new Date(Date.parse(today) - offset * 86_400_000).toISOString().slice(0, 10);
  } else {
    const md = match[3]!.padStart(2, '0') + '-' + match[4]!.padStart(2, '0');
    const headerYear = header?.month === Number(match[3]) ? header.year : undefined;
    const recentYear = Number(today.slice(0, 4)) - (md > today.slice(5) ? 1 : 0);
    const year = match[2] ?? headerYear ?? recentYear;
    day = year + '-' + md;
  }
  return match[5] ? day + ' ' + match[5] : day;
}

function merchant(value: string): boolean {
  return value.length <= 200 && /[\p{L}]/u.test(value) && !SUMMARY.test(value) &&
    !LIST_HEADER.test(value) && !VOUCHER.test(value) && !WHEN.test(value) &&
    !/^(?:微信支付|微信$|完成|查看|返回|(?:支付|付款|交易|收款)(?:时间|金额|方式|单号)|实付|商户单号|订单号|账单详情|服务通知|更多服务|零钱$|\d{4}年)/.test(value);
}

function listRows(lines: OcrLine[], today: string, header: boolean) {
  const rows: WechatBillRow[] = [];
  const rejected = new Set<OcrLine>();
  let period: { year: string; month: number } | undefined;
  for (const [i, entry] of lines.entries()) {
    const line = entry.text;
    const month = /^(\d{4})年(\d{1,2})月(?!\d)/.exec(line);
    if (month) period = { year: month[1]!, month: Number(month[2]) };
    const next = lines[i + 1]?.caption ?? '';
    // A faint minus can disappear. Require both list and date evidence before
    // accepting an unsigned amount, and leave the direction for manual review.
    const signed = LIST_MONEY.exec(line);
    const money = signed ?? (header && WHEN.test(next) ? UNSIGNED_COLUMN.exec(line) : null);
    if (!money) continue;
    const amountCents = cents(money.at(-1)!);
    if (amountCents === null) continue;

    // Vision may place the right-hand amount next to the merchant, on a line
    // of its own, or next to the smaller time caption below the merchant.
    const left = line.slice(0, money.index).trim();
    const caption = dateLabel(left, today, period);
    let note = left && !caption ? left : lines[i - 1]?.caption ?? '';
    let below = lines[i + 1];
    if (!left && !merchant(note) && merchant(next) && dateLabel(lines[i + 2]?.caption ?? '', today, period)) {
      // The top of a large amount can be above its merchant's Vision box.
      note = next;
      below = lines[i + 2];
    }
    const inline = / (今天|昨天|前天|\d{1,4}[年月/.-]\d.*)$/.exec(note);
    const inlineDate = inline && dateLabel(inline[0], today, period);
    if (inline && inlineDate) note = note.slice(0, inline.index);
    if (!merchant(note) || LIST_MONEY.test(note)) continue;
    const type = signed ? (signed[1] === '-' ? TYPE_EXPENSE : TYPE_INCOME) : null;
    let date = caption ?? inlineDate;
    let status = '';
    if (!date && below) {
      date = dateLabel(below.caption, today, period);
      if (date) status = below.text;
    }
    const isRefundCandidate = /退款|退回/.test(note) || REFUND_STATUS.test(status) || / (退款|退回)$/.test(status);
    if (EXCLUDED.test(note) || EXCLUDED.test(status) || (isRefundCandidate && type !== TYPE_INCOME)) {
      rejected.add(entry);
      continue;
    }
    rows.push({ type, amountCents, note, date, isRefundCandidate });
  }
  return { rows, rejected };
}

/** Read only within this card. A field's value can be in the next Vision box. */
function field(lines: string[], label: RegExp): string {
  const index = lines.findIndex((line) => label.test(line));
  if (index < 0) return '';
  return lines[index]!.replace(label, '').replace(/^ *:? */, '') || lines[index + 1] || '';
}

function voucher(lines: string[], today: string): WechatBillRow | null {
  const income = lines.some((line) => /收款凭证|收款成功/.test(line));
  // Do not turn an explicitly positive amount on an expense card into a debit.
  const unsigned = (value: string) => value.replace(income ? /^(¥ *)?\+ */ : /^(¥ *)?- */, '$1');
  // Keep the amount when Vision grouped the card heading and price together.
  const inline = lines[0]!.replace(VOUCHER, '').replace(/^ *:? */, '');
  if (inline && MONEY.test(unsigned(inline)) && lines[0] !== inline) lines.splice(1, 0, inline);
  const actual = field(lines, /^(?:实付|实际支付|实际付款)(?:金额)?/);
  const labelled = field(lines, /^(?:支付|付款|交易|消费|收款)?金额/);
  const amounts = lines.filter((line, i) =>
    /[¥.元]/.test(line) && MONEY.test(unsigned(line)) && !SUMMARY.test(lines[i - 1] ?? ''));
  const amount = actual || labelled || (amounts.length === 1 ? amounts[0]! : '');
  const amountCents = cents(unsigned(amount));
  if (amountCents === null) return null;
  const counterparty = field(lines, income ? /^(?:付款方|付款人|交易对象)/ :
    /^(?:收款方全称|收款方|收款商户|收款人|商户名称|商家名称|商户全称|交易对象|付款给|(?:商户|商家)(?!消费|单号|订单号))/);
  const index = lines.indexOf(amount);
  const adjacent = index < 0 ? '' : [lines[index - 1] ?? '', lines[index + 1] ?? ''].find(merchant);
  const note = merchant(counterparty) ? counterparty : adjacent || field(lines, /^(?:商品说明|商品名称|商品)/);
  const timeLabel = /^(?:支付|付款|交易|收款)(?:成功)?时间/;
  const time = lines.filter((line) => timeLabel.test(line)).length === 1 ? field(lines, timeLabel) : '';
  let date = dateLabel(time, today);
  if (date && !date.includes(' ')) {
    const timeIndex = lines.findIndex((line) => timeLabel.test(line));
    const next = lines[timeIndex + (lines[timeIndex + 1] === time ? 2 : 1)] ?? '';
    if (/^\d{1,2}:\d{2}(?::\d{2})?$/.test(next)) date += ' ' + next;
  }
  return {
    type: income ? TYPE_INCOME : TYPE_EXPENSE, amountCents, date,
    note: merchant(note) ? note : '', method: field(lines, /^(?:支付|付款|收款)方式/),
    isRefundCandidate: false,
  };
}

export function wechatBillRows(text: string, source: AiBillOcrSourceHint, today: string) {
  const layout = text.normalize('NFKC').replace(/[−﹣]/g, '-').split(/\r\n?|\n/)
    .map(normalizeLine).filter((line) => line.text);
  const lines = layout.map((line) => line.text);
  const wechat = lines.some((line) => /微信(?:支付|收款|账单)/.test(line));
  const croppedVoucher = lines.some((line) => /^(支付|付款)凭证/.test(line)) &&
    lines.some((line) => /^(收款方|交易对象|查看账单详情)/.test(line));
  if (!wechat && (source === 'alipay' || lines.some((line) => line.includes('支付宝')) ||
      (source === 'bank' && !croppedVoucher))) return null;

  const header = lines.some((line) => LIST_HEADER.test(line));
  const starts = lines.flatMap((line, i) => VOUCHER.test(line) || SPECIAL_MESSAGE.test(line) ? [i] : []);
  if (header || starts.length === 0) {
    const { rows, rejected } = listRows(layout, today, header);
    if (rows.length && (header || wechat || source === 'wechat' || rows.some((r) => r.date))) {
      return { rows, cropped: !header && !wechat };
    }
    if (header && !starts.length) {
      const amounts = layout.filter((line) => /\d\.\d{2}/.test(line.text) && !WHEN.test(line.caption));
      if (amounts.length && amounts.every((line) => rejected.has(line) || SUMMARY.test(line.text) || EXCLUDED.test(line.text))) {
        return { rows: [], cropped: false };
      }
    }
  }
  if (wechat || source === 'wechat' || croppedVoucher) {
    // The top message may be clipped just above the price. Do not discard it
    // merely because the next fully visible message has its own heading.
    const prefix = lines.slice(0, starts[0]);
    if (prefix.some((line) => /^(?:完成|查看详情|收款方|商户名称|交易对象|支付时间|支付金额|实付金额)/.test(line))) {
      starts.unshift(0);
    }
  }
  if (!starts.length) return null;
  const rows: WechatBillRow[] = [];
  let rejected = 0;
  for (const [i, start] of starts.entries()) {
    const card = lines.slice(start, starts[i + 1]);
    if (card.some((line) => EXCLUDED.test(line) || REFUND_STATUS.test(line) || line.includes('确认支付'))) {
      rejected++;
      continue;
    }
    const row = voucher(card, today);
    if (row) rows.push(row);
  }
  // Explicit exclusions are authoritative. Only fall back to the model when
  // the layout is inconclusive, e.g. a cropped card without a readable price.
  return rows.length || rejected === starts.length ? { rows, cropped: false } : null;
}
