import Combine
import Foundation

/// Owned by one FamilySession (one server, login and API identity). This registry cannot send writes.
@MainActor final class FamilyBillReceipts: ObservableObject {
    private struct Grant: Hashable {
        let userId, spaceId, grantId: String
        init(_ scope: FamilyScope) {
            userId = scope.userId
            spaceId = scope.spaceId
            grantId = scope.grantId
        }
    }

    private struct Entry {
        let ticket: FamilyBillTicket
        var sending: Bool
    }

    @Published private var entries: [Grant: Entry] = [:]

    func retainAuthorized(_ scopes: [FamilyScope]) {
        let allowed = Set(scopes.filter { $0.role != .viewer }.map(Grant.init))
        entries = entries.filter { allowed.contains($0.key) }
    }

    func revoke(_ scope: FamilyScope) { entries[Grant(scope)] = nil }

    func pending(in scope: FamilyScope) -> FamilyBillTicket? {
        scope.role == .viewer ? nil : entries[Grant(scope)]?.ticket
    }

    func sending(in scope: FamilyScope) -> Bool { entries[Grant(scope)]?.sending == true }

    fileprivate func reserve(_ change: FamilyBillChange) -> Bool {
        let key = Grant(change.scope)
        guard entries[key] == nil else { return false }
        entries[key] = Entry(ticket: change.ticket, sending: true)
        return true
    }

    fileprivate func finish(_ ticket: FamilyBillTicket, in scope: FamilyScope, unknown: Bool = false) {
        let key = Grant(scope)
        guard entries[key]?.ticket == ticket else { return }
        if unknown { entries[key]?.sending = false }
        else { entries[key] = nil }
    }
}

@MainActor protocol FamilyBillAccess: AnyObject {
    var billReceipts: FamilyBillReceipts { get }
    func isCurrent(_ scope: FamilyScope) -> Bool
    func onClear(_ cleanup: @escaping @MainActor () -> Void) -> UUID
    func removeCleanup(_ id: UUID)
    func get<T: Decodable>(_ path: String, in scope: FamilyScope, query: [String: String]) async throws -> T
    func write<T: Decodable>(_ path: String, in scope: FamilyScope, method: String,
                             fields: [String: JSONValue], operationId: String, status: Int) async throws -> T
}

extension FamilySession: FamilyBillAccess {}

@MainActor final class FamilyBillStore: ObservableObject {
    private let session: any FamilyBillAccess
    private let scope: FamilyScope
    private var cleanup: UUID?
    @Published private(set) var book: FamilyBillBook?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var error: String?
    @Published private(set) var missingReceipt: FamilyBillTicket?

    init(session: any FamilyBillAccess, scope: FamilyScope) {
        self.session = session
        self.scope = scope
    }

    private var active: Bool { !Task.isCancelled && session.isCurrent(scope) }
    private func current(_ id: UUID) -> Bool { cleanup == id && active }
    private var receipts: FamilyBillReceipts { session.billReceipts }
    var writable: Bool {
        cleanup != nil && session.isCurrent(scope) && scope.role != .viewer && !busy && book != nil &&
            error == nil && receipts.pending(in: scope) == nil
    }

    func open() async {
        guard active, cleanup == nil else { return }
        cleanup = session.onClear { [weak self] in self?.clear() }
        await refresh()
    }

    func close() {
        if let cleanup { session.removeCleanup(cleanup) }
        clear()
    }

    private func clear() {
        cleanup = nil
        book = nil
        notice = nil
        error = nil
        missingReceipt = nil
        busy = false
    }

    func refresh() async {
        guard active, let cleanup, !busy, !receipts.sending(in: scope) else { return }
        busy = true
        defer { if self.cleanup == cleanup { busy = false } }
        notice = nil
        await readFirstPage(cleanup)
    }

    private func readFirstPage(_ id: UUID) async {
        guard current(id) else { return }
        book = nil
        error = nil
        do {
            var accounts: FamilyBillAccounts = try await session.get("/accounts", in: scope, query: [:])
            guard current(id) else { return }
            let categories: FamilyBillCategories = try await session.get("/categories", in: scope, query: [:])
            guard current(id) else { return }
            let page: FamilyBillPage = try await session.get("/transactions", in: scope, query: [:])
            guard current(id) else { return }
            // Another member may have posted between the two reads. Reconcile once
            // without ever publishing mixed totals or repeating a mutation.
            if accounts.revision != page.revision {
                accounts = try await session.get("/accounts", in: scope, query: [:])
                guard current(id) else { return }
                guard accounts.revision == page.revision else {
                    error = "共享收支又有变化，请重新读取余额和收支。"
                    return
                }
            }
            book = try FamilyBillBook(scope: scope, accounts: accounts, categories: categories, page: page)
        } catch {
            guard current(id) else { return }
            self.error = "无法读取共享账户和收支，请重新读取。"
        }
    }

    func next() async {
        guard active, let cleanup, !busy, let cursor = book?.nextCursor else { return }
        busy = true
        defer { if self.cleanup == cleanup { busy = false } }
        do {
            let page: FamilyBillPage = try await session.get("/transactions", in: scope, query: ["cursor": cursor])
            guard current(cleanup) else { return }
            try book?.append(page)
        } catch let failure as APIError where failure.status == 409 && failure.code == "SPACE_PAGE_CHANGED" {
            guard current(cleanup) else { return }
            await readFirstPage(cleanup)
            if current(cleanup), book != nil { notice = "共享收支已变化，已从第一笔重新读取。" }
        } catch {
            guard current(cleanup) else { return }
            book = nil
            self.error = "无法核对下一页，请从头读取共享收支。"
        }
    }

    /// The only write path. Invalidate the reviewed snapshot before the first suspension, even on failure.
    func confirm(_ change: FamilyBillChange) async {
        guard active, let cleanup, writable, change.scope == scope, change.bookId == book?.id,
              receipts.reserve(change) else { return }
        busy = true
        defer { if self.cleanup == cleanup { busy = false } }
        notice = nil
        missingReceipt = nil
        book = nil
        let ticket = change.ticket
        do {
            let result: JSONValue = try await session.write(ticket.path, in: scope, method: ticket.method,
                fields: change.fields, operationId: ticket.operationId, status: ticket.status)
            guard current(cleanup), ticket.accepts(result, in: scope) else { throw APIError.invalidResponse }
            notice = "共享账单已\(ticket.action)。"
        } catch let failure as APIError where current(cleanup) && failure.isDefinitiveWriteRejection {
            notice = failure.status == 409 ? "原单或操作已变化，请按最新记录重新核对。" : "本次提交未通过，请重新核对账单内容。"
        } catch {
            receipts.finish(ticket, in: scope, unknown: true)
            guard current(cleanup) else { return }
            notice = "写入结果未知。请查回执，避免重复记账。"
            return
        }
        receipts.finish(ticket, in: scope)
        await readFirstPage(cleanup)
    }

    func check(_ ticket: FamilyBillTicket) async {
        guard active, let cleanup, !busy, receipts.pending(in: scope) == ticket, !receipts.sending(in: scope) else { return }
        busy = true
        defer { if self.cleanup == cleanup { busy = false } }
        missingReceipt = nil
        do {
            let value: JSONValue = try await session.get("/operations/" + ticket.operationId, in: scope, query: [:])
            guard current(cleanup), receipts.pending(in: scope) == ticket else { return }
            guard ticket.acceptsReceipt(value, in: scope) else { throw APIError.invalidResponse }
            receipts.finish(ticket, in: scope)
            notice = "已查到\(ticket.action)回执。当前记录以最新列表为准。"
            await readFirstPage(cleanup)
        } catch {
            guard current(cleanup), receipts.pending(in: scope) == ticket else { return }
            if (error as? APIError)?.status == 404 {
                notice = "未查到回执，仍有可能已入账。请先核对最新收支。"
                missingReceipt = ticket
                await readFirstPage(cleanup)
            } else {
                notice = "暂时无法确认回执，请稍后再查。"
            }
        }
    }

    func acknowledgeReview(_ ticket: FamilyBillTicket) {
        guard active, !busy, book != nil, missingReceipt == ticket, receipts.pending(in: scope) == ticket else { return }
        receipts.finish(ticket, in: scope)
        missingReceipt = nil
        notice = "已结束回执查询。本次结果仍未知，请勿重复记账。"
    }
}
