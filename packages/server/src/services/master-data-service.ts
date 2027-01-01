/**
 * Master-data service: categories, accounts, and the derived tag vocabulary.
 *
 * Contract (T7 PRD):
 *   * seeded rows carry `is_builtin = 1` and **cannot be deleted** — they can be
 *     renamed and recoloured, because the preset name is a suggestion, not a
 *     constraint;
 *   * deleting a category or account is a SOFT delete. Existing transactions keep
 *     referencing it and must still render a name, so nothing cascades onto
 *     historical rows;
 *   * a soft-deleted category stops being selectable, which is enforced by the
 *     transaction service's reference check rather than here;
 *   * tags have no table — the NAME is the identity (design.md §3) — so renaming or
 *     deleting one means rewriting `tags_json` on every referencing transaction, in
 *     one transaction, reusing the shared tag parser so the de-duplication rule
 *     cannot drift.
 */
import { randomUUID } from 'node:crypto';
import { ACCOUNT_TYPE_CREDIT_CARD } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { normaliseTags, parseTagsJson, serialiseTags } from './tags.js';
import { ConflictError, NotFoundError, ValidationError } from './transaction-service.js';
import { TagCatalogService } from './tag-catalog-service.js';

// ── categories ──────────────────────────────────────────────────────────────

/** Category/account kinds, mirroring the reference model. */
export const CATEGORY_TYPE_EXPENSE = 0;
export const CATEGORY_TYPE_INCOME = 1;

const ACCOUNT_TYPES = [0, 1, 2, 3, 4, 5] as const;

interface CategoryRow {
  readonly id: string;
  readonly name: string;
  readonly type: number;
  readonly parent_id: string | null;
  readonly icon: string;
  readonly color: number;
  readonly sort_order: number;
  readonly is_builtin: number;
  readonly deleted: number;
  readonly updated_at: number;
}

interface AccountRow {
  readonly id: string;
  readonly name: string;
  readonly type: number;
  readonly initial_balance_cents: number;
  readonly disabled: number;
  readonly is_default_payment: number;
  readonly icon: string;
  readonly color: number;
  readonly include_in_assets: number;
  readonly sort_order: number;
  readonly is_builtin: number;
  readonly deleted: number;
  readonly updated_at: number;
}

export interface CategoryDto {
  readonly id: string;
  readonly name: string;
  readonly type: number;
  readonly parentId: string | null;
  readonly icon: string;
  readonly color: number;
  readonly sortOrder: number;
  readonly isBuiltin: boolean;
  readonly updatedAt: number;
}

export interface AccountDto {
  readonly id: string;
  readonly name: string;
  readonly type: number;
  readonly initialBalanceCents: number;
  readonly disabled: boolean;
  readonly isDefaultPayment: boolean;
  readonly icon: string;
  readonly color: number;
  readonly includeInAssets: boolean;
  readonly sortOrder: number;
  readonly isBuiltin: boolean;
  readonly updatedAt: number;
}

function toCategoryDto(row: CategoryRow): CategoryDto {
  return {
    id: row.id,
    name: row.name,
    type: row.type,
    parentId: row.parent_id,
    icon: row.icon,
    color: row.color,
    sortOrder: row.sort_order,
    isBuiltin: row.is_builtin === 1,
    updatedAt: row.updated_at,
  };
}

function toAccountDto(row: AccountRow): AccountDto {
  return {
    id: row.id,
    name: row.name,
    type: row.type,
    initialBalanceCents: row.initial_balance_cents,
    disabled: row.disabled === 1,
    isDefaultPayment: row.is_default_payment === 1,
    icon: row.icon,
    color: row.color,
    includeInAssets: row.include_in_assets === 1,
    sortOrder: row.sort_order,
    isBuiltin: row.is_builtin === 1,
    updatedAt: row.updated_at,
  };
}

/** Platform imports may auto-create a missing account. A suspended match is not missing. */
export function platformAccount(db: Db, name: string) {
  return db.prepare(
    'SELECT id, disabled FROM accounts WHERE name = ? AND deleted = 0 ORDER BY disabled, sort_order, id LIMIT 1',
  ).get(name) as { id: string; disabled: number } | undefined;
}

export interface MasterDataServiceOptions {
  readonly now?: () => number;
}

export class MasterDataService {
  private readonly db: Db;
  private readonly now: () => number;
  private readonly tagCatalog: TagCatalogService;

  constructor(db: Db, options: MasterDataServiceOptions = {}) {
    this.db = db;
    this.now = options.now ?? (() => Date.now());
    this.tagCatalog = new TagCatalogService(db, this.now);
  }

  // ── categories ────────────────────────────────────────────────────────────

  listCategories(type?: number, includeDeleted = false): CategoryDto[] {
    const allRows =
      type === undefined
        ? (this.db
            .prepare('SELECT * FROM categories ORDER BY type, sort_order, name')
            .all() as CategoryRow[])
        : (this.db
            .prepare('SELECT * FROM categories WHERE type = ? ORDER BY sort_order, name')
            .all(type) as CategoryRow[]);
    const rows = includeDeleted ? allRows : allRows.filter((row) => row.deleted === 0);
    return rows.map(toCategoryDto);
  }

  /** Includes soft-deleted rows; used to resolve a historical transaction's name. */
  getCategory(id: string, includeDeleted = false): CategoryDto | undefined {
    const row = this.db
      .prepare(`SELECT * FROM categories WHERE id = ?${includeDeleted ? '' : ' AND deleted = 0'}`)
      .get(id) as CategoryRow | undefined;
    return row === undefined ? undefined : toCategoryDto(row);
  }

  getCategoryOrThrow(id: string): CategoryDto {
    const found = this.getCategory(id);
    if (found === undefined) throw new NotFoundError('Category not found.');
    return found;
  }

  private hasChildren(id: string): boolean {
    const row = this.db
      .prepare('SELECT 1 AS x FROM categories WHERE parent_id = ? AND deleted = 0 LIMIT 1')
      .get(id) as { x: number } | undefined;
    return row !== undefined;
  }

  private requireParentId(value: unknown, type: number, categoryId?: string): string | null {
    if (value === undefined || value === null || value === '') return null;
    const parentId = typeof value === 'string' ? value.trim() : '';
    if (parentId === '') throw new ValidationError('parentId must be a category id or null.');
    if (categoryId === parentId) {
      throw new ValidationError('A category cannot be its own parent.');
    }
    if (type !== CATEGORY_TYPE_EXPENSE) {
      throw new ValidationError('Only expense categories can have a parent.');
    }
    const parent = this.db
      .prepare('SELECT type, parent_id FROM categories WHERE id = ? AND deleted = 0')
      .get(parentId) as { type: number; parent_id: string | null } | undefined;
    if (parent === undefined)
      throw new ValidationError(`Unknown or deleted parent category: ${parentId}`);
    if (parent.type !== CATEGORY_TYPE_EXPENSE) {
      throw new ValidationError('A parent must be an expense category.');
    }
    if (parent.parent_id !== null) {
      throw new ValidationError('Only one parent level is supported.');
    }
    return parentId;
  }
  private nextSortOrder(table: 'categories' | 'accounts', type?: number): number {
    const row = (
      type === undefined
        ? this.db.prepare(`SELECT MAX(sort_order) AS m FROM ${table}`).get()
        : this.db.prepare(`SELECT MAX(sort_order) AS m FROM ${table} WHERE type = ?`).get(type)
    ) as { m: number | null };
    return (row.m ?? -1) + 1;
  }

  createCategory(input: {
    readonly name?: unknown;
    readonly type?: unknown;
    readonly icon?: unknown;
    readonly color?: unknown;
    readonly sortOrder?: unknown;
    readonly parentId?: unknown;
  }): CategoryDto {
    const name = this.requireName(input.name);
    const type = this.requireCategoryType(input.type);
    const icon = this.requireIcon(input.icon);
    const color = this.requireColor(input.color);
    const parentId = this.requireParentId(input.parentId, type);
    const sortOrder =
      typeof input.sortOrder === 'number' && Number.isInteger(input.sortOrder)
        ? input.sortOrder
        : this.nextSortOrder('categories', type);

    const id = randomUUID();
    this.db
      .prepare(
        `INSERT INTO categories (id, name, type, parent_id, icon, color, sort_order, is_builtin, deleted, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0, ?)`,
      )
      .run(id, name, type, parentId, icon, color, sortOrder, this.now());

    return this.getCategoryOrThrow(id);
  }

  updateCategory(
    id: string,
    input: {
      readonly name?: unknown;
      readonly icon?: unknown;
      readonly color?: unknown;
      readonly sortOrder?: unknown;
      readonly parentId?: unknown;
    },
  ): CategoryDto {
    // Builtin rows are editable: the preset name is a default, not a lock.
    const current = this.getCategoryOrThrow(id);
    const nextParentId =
      input.parentId === undefined
        ? current.parentId
        : this.requireParentId(input.parentId, current.type, id);
    if (nextParentId !== null && this.hasChildren(id)) {
      throw new ValidationError('A category with children cannot become a child.');
    }

    const updates: string[] = [];
    const params: (string | number | null)[] = [];

    if (input.name !== undefined) {
      updates.push('name = ?');
      params.push(this.requireName(input.name));
    }
    if (input.icon !== undefined) {
      updates.push('icon = ?');
      params.push(this.requireIcon(input.icon));
    }
    if (input.color !== undefined) {
      updates.push('color = ?');
      params.push(this.requireColor(input.color));
    }

    if (input.parentId !== undefined) {
      updates.push('parent_id = ?');
      params.push(nextParentId);
    }
    if (input.sortOrder !== undefined) {
      if (typeof input.sortOrder !== 'number' || !Number.isInteger(input.sortOrder)) {
        throw new ValidationError('sortOrder must be an integer.');
      }
      updates.push('sort_order = ?');
      params.push(input.sortOrder);
    }

    if (updates.length === 0) return this.getCategoryOrThrow(id);

    updates.push('updated_at = MAX(updated_at + 1, ?)');
    params.push(this.now());
    params.push(id);
    this.db.prepare(`UPDATE categories SET ${updates.join(', ')} WHERE id = ?`).run(...params);

    return this.getCategoryOrThrow(id);
  }

  /**
   * Soft-deletes a category. Builtin categories refuse (PRD R3).
   *
   * Historical transactions are deliberately left alone: rewriting them would
   * falsify the ledger. Their category name still resolves via
   * `getCategory(id, true)`, and recurring rules that could never confirm against a
   * deleted category are retired in the same transaction so the pending queue cannot
   * dead-end.
   */
  deleteCategory(id: string): void {
    const category = this.getCategoryOrThrow(id);
    if (category.isBuiltin) {
      throw new ValidationError('A builtin category cannot be deleted.');
    }
    const at = this.now();
    this.db.transaction(() => {
      this.db
        .prepare('UPDATE categories SET parent_id = NULL, deleted = 1, updated_at = ? WHERE id = ?')
        .run(at, id);
      this.db
        .prepare('UPDATE categories SET parent_id = NULL, updated_at = MAX(updated_at + 1, ?) WHERE parent_id = ?')
        .run(at, id);
      // A rule is a definition of future bills, so deleting the category should stop it
      // too; already-confirmed and ignored occurrences are history and stay visible.
      this.db
        .prepare(
          'UPDATE recurring_rules SET deleted = 1, updated_at = ? WHERE deleted = 0 AND category_id = ?',
        )
        .run(at, id);
      this.db
        .prepare(
          "UPDATE recurring_occurrences SET deleted = 1, updated_at = ? WHERE deleted = 0 AND status = 'pending' AND category_id = ?",
        )
        .run(at, id);
    })();
  }

  /** How many live transactions reference a category. */
  countTransactionsForCategory(id: string): number {
    const row = this.db
      .prepare('SELECT COUNT(*) AS c FROM transactions WHERE category_id = ? AND deleted = 0')
      .get(id) as { c: number };
    return row.c;
  }

  // ── accounts ──────────────────────────────────────────────────────────────

  listAccounts(includeDeleted = false): AccountDto[] {
    const rows = this.db
      .prepare('SELECT * FROM accounts ORDER BY sort_order, name, id')
      .all() as AccountRow[];
    return rows.filter((row) => includeDeleted || (row.deleted === 0 && row.disabled === 0)).map(toAccountDto);
  }

  getAccount(id: string, includeDeleted = false): AccountDto | undefined {
    const row = this.db
      .prepare(`SELECT * FROM accounts WHERE id = ?${includeDeleted ? '' : ' AND deleted = 0 AND disabled = 0'}`)
      .get(id) as AccountRow | undefined;
    return row === undefined ? undefined : toAccountDto(row);
  }

  getAccountOrThrow(id: string): AccountDto {
    const found = this.getAccount(id);
    if (found === undefined) throw new NotFoundError('Account not found.');
    return found;
  }

  /** Management includes suspended accounts. New entries only see usable accounts. */
  private managedAccount(id: string): AccountDto {
    const row = this.db.prepare('SELECT * FROM accounts WHERE id = ? AND deleted = 0').get(id) as AccountRow | undefined;
    if (!row) throw new NotFoundError('Account not found.');
    return toAccountDto(row);
  }

  private checkAccountVersion(account: AccountDto, expected: unknown): void {
    if (!Number.isSafeInteger(expected)) throw new ValidationError('expectedUpdatedAt is required.');
    if (account.updatedAt !== expected) throw new ConflictError('账户已变化，请刷新后重新核对。');
  }

  accountUsage(id: string) {
    const account = this.managedAccount(id);
    const counts = this.db.prepare(`
      SELECT (SELECT COUNT(*) FROM salary_records WHERE deleted = 0 AND account_id = @id) AS salaries,
             (SELECT COUNT(*) FROM transfers WHERE deleted = 0 AND (from_account_id = @id OR to_account_id = @id)) AS transfers,
             (SELECT COUNT(*) FROM account_reconciliation_adjustments WHERE account_id = @id AND reversed_at IS NULL) AS adjustments,
             (SELECT COUNT(*) FROM recurring_rules WHERE deleted = 0 AND account_id = @id) AS recurringRules,
             (SELECT COUNT(*) FROM recurring_occurrences WHERE deleted = 0 AND status = 'pending' AND account_id = @id) AS pending
    `).get({ id }) as { salaries: number; transfers: number; adjustments: number; recurringRules: number; pending: number };
    return { ...counts, transactions: this.countTransactionsForAccount(id), updatedAt: account.updatedAt };
  }

  setAccountDisabled(id: string, disabled: unknown, expectedUpdatedAt: unknown): AccountDto {
    if (typeof disabled !== 'boolean') throw new ValidationError('disabled must be a boolean.');
    return this.db.transaction(() => {
      const current = this.managedAccount(id);
      this.checkAccountVersion(current, expectedUpdatedAt);
      if (current.disabled === disabled) return current;
      if (disabled) {
        if (current.isBuiltin) throw new ValidationError('默认账户不能停用。');
        if (current.isDefaultPayment) throw new ValidationError('请先更换默认支付账户，再停用当前账户。');
        if (this.listAccounts().length <= 1) throw new ValidationError('至少保留一个可用账户。');
      }
      this.db.prepare('UPDATE accounts SET disabled = ?, updated_at = ? WHERE id = ?')
        .run(disabled ? 1 : 0, Math.max(this.now(), current.updatedAt + 1), id);
      return this.managedAccount(id);
    }).immediate();
  }

  createAccount(input: {
    readonly name?: unknown;
    readonly type?: unknown;
    readonly initialBalanceCents?: unknown;
    readonly sortOrder?: unknown;
    readonly isDefaultPayment?: unknown;
    readonly icon?: unknown;
    readonly color?: unknown;
    readonly includeInAssets?: unknown;
  }): AccountDto {
    const name = this.requireName(input.name);
    const type = this.requireAccountType(input.type);
    const balance = this.requireBalance(input.initialBalanceCents);
    const sortOrder =
      typeof input.sortOrder === 'number' && Number.isInteger(input.sortOrder)
        ? input.sortOrder
        : this.nextSortOrder('accounts');
    const isDefaultPayment = this.requireBoolean(input.isDefaultPayment, false);
    const icon = this.requireIcon(input.icon);
    const color = this.requireColor(input.color);
    const includeInAssets = this.requireBoolean(input.includeInAssets, true);

    const id = randomUUID();
    this.db.transaction(() => {
      if (isDefaultPayment) {
        this.clearDefaultPayment();
      }
      this.db
        .prepare(
          `INSERT INTO accounts
             (id, name, type, initial_balance_cents, sort_order, is_builtin, deleted,
              updated_at, is_default_payment, icon, color, include_in_assets)
           VALUES (?, ?, ?, ?, ?, 0, 0, ?, ?, ?, ?, ?)`,
        )
        .run(id, name, type, balance, sortOrder, this.now(), isDefaultPayment ? 1 : 0,
          icon, color, includeInAssets ? 1 : 0);
    }).immediate();

    return this.getAccountOrThrow(id);
  }

  private checkInvestments(id: string): void {
    if (this.db.prepare('SELECT 1 FROM investment_events WHERE account_id=? LIMIT 1').get(id)) {
      throw new ConflictError('该账户有投资记录，不能删除或改为信用卡。可停用以保留历史。');
    }
  }

  private checkInstallments(id: string) {
    if (this.db.prepare(`SELECT 1 FROM installment_plans p JOIN transactions t ON t.id=p.purchase_id
      WHERE t.account_id=? LIMIT 1`).get(id)) {
      throw new ConflictError('这张信用卡有关联分期，请先取消分期再更换类型或删除。');
    }
  }

  updateAccount(
    id: string,
    input: {
      readonly name?: unknown;
      readonly type?: unknown;
      readonly initialBalanceCents?: unknown;
      readonly sortOrder?: unknown;
      readonly expectedUpdatedAt?: unknown;
      readonly isDefaultPayment?: unknown;
      readonly icon?: unknown;
      readonly color?: unknown;
      readonly includeInAssets?: unknown;
    },
  ): AccountDto {
    const current = this.managedAccount(id);
    if (input.expectedUpdatedAt !== undefined) this.checkAccountVersion(current, input.expectedUpdatedAt);

    const updates: string[] = [];
    const params: (string | number | null)[] = [];

    if (input.name !== undefined) {
      updates.push('name = ?');
      params.push(this.requireName(input.name));
    }
    if (input.type !== undefined) {
      updates.push('type = ?');
      const type = this.requireAccountType(input.type);
      if (type !== current.type) this.checkInstallments(id);
      params.push(type);
    }
    if (input.initialBalanceCents !== undefined) {
      updates.push('initial_balance_cents = ?');
      params.push(this.requireBalance(input.initialBalanceCents));
    }

    if (input.sortOrder !== undefined) {
      if (typeof input.sortOrder !== 'number' || !Number.isInteger(input.sortOrder)) {
        throw new ValidationError('sortOrder must be an integer.');
      }
      updates.push('sort_order = ?');
      params.push(input.sortOrder);
    }

    let nextDefault: boolean | undefined;
    if (input.isDefaultPayment !== undefined) {
      nextDefault = this.requireBoolean(input.isDefaultPayment);
      if (nextDefault && current.disabled) throw new ValidationError('停用账户不能设为默认支付账户。');
      updates.push('is_default_payment = ?');
      params.push(nextDefault ? 1 : 0);
    }
    if (input.icon !== undefined) {
      updates.push('icon = ?');
      params.push(this.requireIcon(input.icon));
    }
    if (input.color !== undefined) {
      updates.push('color = ?');
      params.push(this.requireColor(input.color));
    }
    if (input.includeInAssets !== undefined) {
      updates.push('include_in_assets = ?');
      params.push(this.requireBoolean(input.includeInAssets) ? 1 : 0);
    }

    if (updates.length === 0) return current;

    updates.push('updated_at = ?');
    params.push(Math.max(this.now(), current.updatedAt + 1), id, current.updatedAt);
    const result = this.db.transaction(() => {
      if (input.type === ACCOUNT_TYPE_CREDIT_CARD && current.type !== input.type) this.checkInvestments(id);
      if (nextDefault === true) this.clearDefaultPayment(id);
      return this.db.prepare(`UPDATE accounts SET ${updates.join(', ')} WHERE id = ? AND updated_at = ? AND deleted = 0`).run(...params);
    }).immediate();
    if (!result.changes) throw new ConflictError('账户已变化，请刷新后重新核对。');
    return this.managedAccount(id);
  }

  deleteAccount(id: string): void {
    const account = this.getAccountOrThrow(id);
    this.checkInstallments(id);
    if (account.isBuiltin) {
      throw new ValidationError('The default account cannot be deleted.');
    }
    if (account.isDefaultPayment) {
      throw new ValidationError('请先更换默认支付账户，再删除当前账户。');
    }
    // The last remaining account must survive, or a new transaction has nothing to
    // be filed under.
    if (this.listAccounts().length <= 1) {
      throw new ValidationError('At least one account must remain.');
    }
    const at = this.now();
    this.db.transaction(() => {
      this.checkInvestments(id);
      this.db.prepare('UPDATE accounts SET deleted = 1, updated_at = ? WHERE id = ?').run(at, id);
      this.db
        .prepare(
          'UPDATE recurring_rules SET deleted = 1, updated_at = ? WHERE deleted = 0 AND account_id = ?',
        )
        .run(at, id);
      this.db
        .prepare(
          "UPDATE recurring_occurrences SET deleted = 1, updated_at = ? WHERE deleted = 0 AND status = 'pending' AND account_id = ?",
        )
        .run(at, id);
    })();
  }

  countTransactionsForAccount(id: string): number {
    const row = this.db
      .prepare('SELECT COUNT(*) AS c FROM transactions WHERE account_id = ? AND deleted = 0')
      .get(id) as { c: number };
    return row.c;
  }

  /** Moves a category one slot up or down within its list. */
  moveCategory(id: string, direction: -1 | 1): CategoryDto[] {
    this.getCategoryOrThrow(id);
    this.moveWithin('categories', id, direction);
    return this.listCategories();
  }

  moveAccount(id: string, direction: -1 | 1): AccountDto[] {
    return this.db.transaction(() => {
      // Old clients could submit the same sortOrder more than once. A strict </> lookup
      // would then skip the adjacent row, including a suspended account still on screen.
      const rows = this.db.prepare(
        'SELECT id, sort_order FROM accounts WHERE deleted = 0 ORDER BY sort_order, name, id',
      ).all() as { id: string; sort_order: number }[];
      const index = rows.findIndex((row) => row.id === id);
      if (index < 0) throw new NotFoundError('Account not found.');
      if (!rows[index + direction]) return this.listAccounts();
      if (rows.some((row, i) => row.sort_order === rows[i - 1]?.sort_order)) {
        const update = this.db.prepare(
          'UPDATE accounts SET sort_order = ?, updated_at = MAX(updated_at + 1, ?) WHERE id = ?',
        );
        const now = this.now();
        rows.forEach((row, i) => {
          const position = i === index ? i + direction : i === index + direction ? index : i;
          if (position !== row.sort_order) update.run(position, now, row.id);
        });
      } else {
        this.moveWithin('accounts', id, direction);
      }
      return this.listAccounts();
    }).immediate();
  }

  /**
   * Swaps `sort_order` with the neighbour in the given direction.
   *
   * Re-numbering the whole list on every move would be simpler but rewrites every
   * row's `updated_at`; swapping two neighbours keeps the change minimal, which
   * matters if a sync layer ever lands on top of this.
   */
  private moveWithin(table: 'categories' | 'accounts', id: string, direction: -1 | 1): void {
    const current = this.db.prepare(`SELECT id, sort_order FROM ${table} WHERE id = ?`).get(id) as {
      id: string;
      sort_order: number;
    };

    const neighbour = (
      direction === -1
        ? this.db
            .prepare(
              `SELECT id, sort_order FROM ${table} WHERE deleted = 0 AND sort_order < ? ORDER BY sort_order DESC LIMIT 1`,
            )
            .get(current.sort_order)
        : this.db
            .prepare(
              `SELECT id, sort_order FROM ${table} WHERE deleted = 0 AND sort_order > ? ORDER BY sort_order ASC LIMIT 1`,
            )
            .get(current.sort_order)
    ) as { id: string; sort_order: number } | undefined;

    if (neighbour === undefined) return;

    const nowMs = this.now();
    const update = this.db.prepare(`UPDATE ${table} SET sort_order = ?, updated_at = MAX(updated_at + 1, ?) WHERE id = ?`);
    const run = this.db.transaction((): void => {
      update.run(neighbour.sort_order, nowMs, current.id);
      update.run(current.sort_order, nowMs, neighbour.id);
    });
    run();
  }

  // ── tags (derived: the name is the identity) ──────────────────────────────

  /** Distinct tag names with live usage counts, most used first. */
  listTagHierarchy() { return this.tagCatalog.list(); }
  createTag(rawName: unknown, parentId?: unknown) { return this.tagCatalog.create(rawName, parentId); }
  updateTag(id: string, input: { name?: unknown; parentId?: unknown }) { return this.tagCatalog.update(id, input); }
  deleteTagById(id: string): void { this.tagCatalog.softDelete(id); }

  listTags(): { name: string; count: number }[] {
    const rows = this.db
      .prepare("SELECT tags_json FROM transactions WHERE deleted = 0 AND tags_json <> '[]'")
      .all() as { tags_json: string }[];

    const counts = new Map<string, number>();
    for (const row of rows) {
      for (const tag of parseTagsJson(row.tags_json)) {
        counts.set(tag, (counts.get(tag) ?? 0) + 1);
      }
    }
    return [...counts.entries()]
      .map(([name, count]) => ({ name, count }))
      .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name));
  }

  /**
   * Renames a tag everywhere it appears.
   *
   * Every referencing row is rewritten in ONE transaction: a partial rewrite would
   * leave the ledger with two spellings of the same tag and the counts would lie.
   */
  renameTag(from: string, to: string): { updated: number } {
    const source = normaliseTags([from])[0];
    const target = normaliseTags([to])[0];
    if (source === undefined) throw new ValidationError('The current tag name is required.');
    if (target === undefined) throw new ValidationError('The new tag name is required.');
    if (source === target) return { updated: 0 };

    const existing = this.tagCatalog.list().find((tag) => tag.name === source);
    const targetExists = this.tagCatalog.list().some((tag) => tag.name === target && tag.id !== existing?.id);
    if (existing && existing.depth === 0 && targetExists && this.tagCatalog.childrenOf(existing.id).length > 0) {
      // Merging a parent into an already-existing name would soft-delete the parent
      // metadata and orphan its active children, which must keep a live root parent.
      throw new ConflictError('Delete or reassign active child tags before merging this tag.');
    }
    const rewrite = this.buildTagRewrite((tags) => tags.map((tag) => (tag === source ? target : tag)));
    const run = this.db.transaction(() => {
      const result = rewrite();
      if (existing) {
        if (targetExists) this.db.prepare('UPDATE tags SET deleted=1,updated_at=? WHERE id=?').run(this.now(), existing.id);
        else this.db.prepare('UPDATE tags SET name=?,updated_at=? WHERE id=?').run(target, this.now(), existing.id);
      }
      return result;
    });
    return run();
  }

  /** Removes a tag from every transaction that carries it. */
  deleteTag(name: string): { updated: number } {
    const target = normaliseTags([name])[0];
    if (target === undefined) throw new ValidationError('A tag name is required.');
    const meta = this.tagCatalog.list().find((tag) => tag.name === target);
    if (meta && meta.depth === 0 && this.tagCatalog.childrenOf(meta.id).length) {
      throw new ConflictError('Delete or reassign active child tags first.');
    }
    const rewrite = this.buildTagRewrite((tags) => tags.filter((tag) => tag !== target));
    const run = this.db.transaction(() => {
      const result = rewrite();
      if (meta) this.db.prepare('UPDATE tags SET deleted=1,updated_at=? WHERE id=?').run(this.now(), meta.id);
      return result;
    });
    return run();
  }

  private buildTagRewrite(transform: (tags: string[]) => string[]): () => { updated: number } {
    return () => this.rewriteTags(transform);
  }

  /**
   * Applies `transform` to the tag list of every live transaction, writing back only
   * the rows whose tags actually changed.
   */
  private rewriteTags(transform: (tags: string[]) => string[]): { updated: number } {
    const rows = this.db
      .prepare('SELECT id, tags_json FROM transactions WHERE deleted = 0')
      .all() as { id: string; tags_json: string }[];

    const updates: { id: string; json: string }[] = [];
    for (const row of rows) {
      const current = parseTagsJson(row.tags_json);
      if (current.length === 0) continue;
      const next = normaliseTags(transform(current));
      const nextJson = serialiseTags(next);
      if (nextJson !== serialiseTags(current)) {
        updates.push({ id: row.id, json: nextJson });
      }
    }

    if (updates.length === 0) return { updated: 0 };

    const nowMs = this.now();
    const statement = this.db.prepare(
      'UPDATE transactions SET tags_json = ?, updated_at = ? WHERE id = ?',
    );
    const run = this.db.transaction((): void => {
      for (const update of updates) {
        statement.run(update.json, nowMs, update.id);
      }
    });
    run();

    return { updated: updates.length };
  }

  // ── validation helpers ────────────────────────────────────────────────────

  private requireName(value: unknown): string {
    if (typeof value !== 'string' || value.trim() === '') {
      throw new ValidationError('A name is required.');
    }
    const name = value.trim();
    if (name.length > 40) throw new ValidationError('The name is too long (max 40).');
    return name;
  }

  private requireCategoryType(value: unknown): number {
    if (value !== CATEGORY_TYPE_EXPENSE && value !== CATEGORY_TYPE_INCOME) {
      throw new ValidationError('type must be 0 (expense) or 1 (income).');
    }
    return value;
  }

  private requireAccountType(value: unknown): number {
    if (typeof value !== 'number' || !(ACCOUNT_TYPES as readonly number[]).includes(value)) {
      throw new ValidationError(`Account type must be one of ${ACCOUNT_TYPES.join(', ')}.`);
    }
    return value;
  }

  private requireBoolean(value: unknown, fallback?: boolean): boolean {
    if (value === undefined && fallback !== undefined) return fallback;
    if (typeof value !== 'boolean') throw new ValidationError('Expected a boolean value.');
    return value;
  }

  private clearDefaultPayment(exceptId?: string): void {
    this.db.prepare(
      `UPDATE accounts SET is_default_payment = 0,
         updated_at = MAX(updated_at + 1, ?)
       WHERE is_default_payment = 1 AND deleted = 0${exceptId === undefined ? '' : ' AND id <> ?'}`,
    ).run(...(exceptId === undefined ? [this.now()] : [this.now(), exceptId]));
  }

  private requireIcon(value: unknown): string {
    if (value === undefined || value === null || value === '') return 'other';
    if (typeof value !== 'string') throw new ValidationError('icon must be a string.');
    const icon = value.trim();
    if (icon.length > 32) throw new ValidationError('icon is too long (max 32).');
    return icon === '' ? 'other' : icon;
  }

  private requireColor(value: unknown): number {
    if (value === undefined || value === null || value === '') return 0xff847d74;
    if (typeof value !== 'number' || !Number.isInteger(value) || value < 0 || value > 0xffffffff) {
      throw new ValidationError('color must be an ARGB integer.');
    }
    return value;
  }

  private requireBalance(value: unknown): number {
    if (value === undefined || value === null || value === '') return 0;
    if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
      throw new ValidationError('initialBalanceCents must be an integer number of cents.');
    }
    return value;
  }
}
