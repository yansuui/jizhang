import Foundation
import XCTest
@testable import Jizhang

private let billAccount = "builtin-default-account"
private let billCategory = "builtin-expense-food"
private let billDate: Int64 = 1_797_000_000_987
private let billUser = "00000000-aaaa-4bbb-8ccc-000000000000"
private let billSpace = "00000000-aaaa-4bbb-8ccc-000000000001"
private let billGrant = "00000000-aaaa-4bbb-8ccc-000000000002"

private func billScope(_ role: FamilyRole = .owner, user: String = billUser,
                       space: String = billSpace, grant: String = billGrant) -> FamilyScope {
    FamilyScope(userId: user, spaceId: space, grantId: grant, name: "家庭共享", role: role)
}

private func billItem(_ id: Int = 1, amount: Int64 = 1234, version: Int64 = 9) -> [String: JSONValue] {
    ["id": .string(String(format: "00000000-0000-4000-8000-%012d", id)), "type": .integer(0),
     "categoryId": .string(billCategory), "accountId": .string(billAccount), "amountCents": .integer(amount),
     "date": .integer(billDate), "note": .string("晚饭"), "updatedAt": .integer(version)]
}

private func billPage(_ ids: ClosedRange<Int> = 1...1, total: Int = 1, cursor: String? = nil,
                      revision: String = "first") -> JSONValue {
    let amount = Int64(total * 1234)
    return .object([
        "revision": .string(revision), "items": .array(ids.map { .object(billItem($0)) }), "total": .integer(Int64(total)),
        "summary": .object(["incomeCents": .integer(0), "expenseCents": .integer(amount), "surplusCents": .integer(-amount)]),
        "limit": .integer(50), "nextCursor": cursor.map(JSONValue.string) ?? .null
    ])
}

private func billResult(_ fields: [String: JSONValue]) -> JSONValue {
    var values = fields
    values["userId"] = .string(billUser)
    values["spaceId"] = .string(billSpace)
    values["grantId"] = .string(billGrant)
    return .object(values)
}

private func billReceipt(_ ticket: FamilyBillTicket, _ result: JSONValue) -> JSONValue {
    billResult(["operationId": .string(ticket.operationId), "method": .string(ticket.method),
                "resource": .string("/api/v1/spaces/\(billSpace)\(ticket.path)"),
                "statusCode": .integer(Int64(ticket.status)), "response": result, "committedAt": .integer(billDate)])
}

@MainActor private final class BillFixture: FamilyBillAccess {
    let billReceipts = FamilyBillReceipts()
    var current: FamilyScope
    var page = billPage()
    var balanceRevisions = [String]()
    var receipt: Result<JSONValue, APIError> = .failure(APIError.invalidResponse)
    var submit: Result<JSONValue, APIError> = .success(billResult(billItem()))
    var reads: [String] = []
    var writes: [String] = []
    var afterSend: (() -> Void)?
    var afterRead: (() -> Void)?
    private var cleanups: [UUID: @MainActor () -> Void] = [:]

    init(_ scope: FamilyScope) { current = scope }

    func isCurrent(_ scope: FamilyScope) -> Bool { current == scope }

    func onClear(_ cleanup: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        cleanups[id] = cleanup
        return id
    }

    func removeCleanup(_ id: UUID) { cleanups[id] = nil }

    func clear() {
        let callbacks = cleanups.values
        cleanups.removeAll()
        for callback in callbacks { callback() }
    }

    func get<T: Decodable>(_ path: String, in scope: FamilyScope, query: [String: String]) async throws -> T {
        XCTAssertEqual(scope, current)
        reads.append(path)
        afterRead?()
        switch path {
        case "/accounts":
            let items = [FamilyBillAccounts.Account(id: billAccount, name: "现金", type: 0, balanceCents: -1234,
                                                    updatedAt: 1, disabled: false),
                         FamilyBillAccounts.Account(id: "old", name: "停用", type: 1, balanceCents: 200,
                                                    updatedAt: 2, disabled: true)]
            let revision = balanceRevisions.isEmpty ? "first" : balanceRevisions.removeFirst()
            return try XCTUnwrap(FamilyBillAccounts(revision: revision, items: items, totalBalanceCents: -1034) as? T)
        case "/categories":
            let items = [FamilyBillCategories.Category(id: billCategory, name: "餐饮", type: 0, updatedAt: 1),
                         FamilyBillCategories.Category(id: "income", name: "其他", type: 1, updatedAt: 2)]
            return try XCTUnwrap(FamilyBillCategories(items: items) as? T)
        case "/transactions":
            if let cursor = query["cursor"] {
                XCTAssertEqual(cursor, "more")
                throw APIError(status: 409, code: "SPACE_PAGE_CHANGED", message: "changed")
            }
            return try page.decode()
        default:
            XCTAssertTrue(path.hasPrefix("/operations/"))
            XCTAssertTrue(query.isEmpty)
            return try receipt.get().decode()
        }
    }

    func write<T: Decodable>(_ path: String, in scope: FamilyScope, method: String, fields: [String: JSONValue],
                             operationId: String, status: Int) async throws -> T {
        XCTAssertEqual(scope, current)
        XCTAssertEqual(path, "/transactions")
        XCTAssertEqual(status, 201)
        XCTAssertEqual(method, "POST")
        XCTAssertEqual(fields["amountCents"], .integer(1234))
        XCTAssertEqual(Set(fields.keys), ["amountCents", "accountId", "categoryId", "type", "date", "note"])
        writes.append(operationId)
        afterSend?()
        return try submit.get().decode()
    }

    func loaded() async throws -> (FamilyBillStore, FamilyBillBook) {
        let store = FamilyBillStore(session: self, scope: current)
        await store.open()
        return (store, try XCTUnwrap(store.book))
    }
}

final class FamilyBillTests: XCTestCase {
    @MainActor func testConcurrentPostRechecksBalancesOnceAndNeverPublishesMixedRevisions() async throws {
        let api = BillFixture(billScope())
        api.balanceRevisions = ["first", "second"]
        api.page = billPage(revision: "second")
        let (store, book) = try await api.loaded()
        XCTAssertEqual(book.accounts.revision, "second")
        XCTAssertEqual(api.reads, ["/accounts", "/categories", "/transactions", "/accounts"])

        api.reads.removeAll()
        api.balanceRevisions = ["first", "third"]
        await store.refresh()
        XCTAssertNil(store.book)
        XCTAssertNotNil(store.error)
        XCTAssertFalse(store.writable)
        XCTAssertEqual(api.reads, ["/accounts", "/categories", "/transactions", "/accounts"])
        XCTAssertTrue(api.writes.isEmpty)
        api.balanceRevisions = ["second"]
        await store.refresh()
        XCTAssertTrue(store.writable)
    }

    @MainActor func testRolesDraftAndOriginalVersion() async throws {
        for role in [FamilyRole.viewer, .editor, .owner] {
            let api = BillFixture(billScope(role))
            let (_, book) = try await api.loaded()
            let bill = try XCTUnwrap(book.items.first)
            XCTAssertEqual(book.accounts.totalBalanceCents, -1034)
            XCTAssertEqual(book.summary.surplusCents, -1234)
            var draft = FamilyBillDraft(book: book, original: bill)
            XCTAssertEqual(try draft.values(), bill.fields)
            XCTAssertNil(FamilyBillChange(book: book, original: bill, values: try draft.values()))
            draft.amount = "0.01"
            let add = FamilyBillChange(book: book, values: try draft.values())
            let edit = FamilyBillChange(book: book, original: bill, values: try draft.values())
            let remove = FamilyBillChange(book: book, original: bill, values: nil)
            XCTAssertEqual(add != nil, role != .viewer)
            XCTAssertEqual(edit != nil, role == .owner)
            XCTAssertEqual(remove != nil, role == .owner)
            if role == .owner {
                XCTAssertEqual(edit?.ticket.method, "PATCH")
                XCTAssertEqual(edit?.fields["amountCents"], .integer(1))
                XCTAssertEqual(edit?.fields["expectedUpdatedAt"], .integer(9))
                XCTAssertEqual(remove?.ticket.method, "DELETE")
                XCTAssertEqual(remove?.ticket.path, "/transactions/" + bill.id)
                XCTAssertEqual(remove?.fields, ["transactionId": .string(bill.id), "expectedUpdatedAt": .integer(9)])
                XCTAssertNotEqual(add?.ticket.operationId, edit?.ticket.operationId)
            }
            XCTAssertTrue(api.writes.isEmpty)
        }
    }

    @MainActor func testDraftRefusesDisabledAndWrongTypeReferencesAndUnsafeAmounts() async throws {
        let (_, book) = try await BillFixture(billScope()).loaded()
        var draft = FamilyBillDraft(book: book, original: book.items.first)
        for amount in ["0", "-0.50", "1.234", "0.001", "90071992547409.92"] {
            draft.amount = amount
            XCTAssertThrowsError(try draft.values())
        }
        draft.amount = "90071992547409.91"
        XCTAssertEqual(try draft.values().amountCents, 9_007_199_254_740_991)
        draft.accountId = "old"
        XCTAssertNil(FamilyBillChange(book: book, values: try draft.values()))
        draft.accountId = billAccount
        draft.type = 1
        XCTAssertNil(FamilyBillChange(book: book, values: try draft.values()))
        draft.categoryId = "income"
        XCTAssertNotNil(FamilyBillChange(book: book, values: try draft.values()))
    }

    @MainActor func testPagesRejectOverlapAndRestartOnVersionConflict() async throws {
        let api = BillFixture(billScope(.viewer))
        api.page = billPage(1...50, total: 51, cursor: "more")
        let (store, first) = try await api.loaded()
        var book = first
        XCTAssertThrowsError(try book.append(billPage(total: 51).decode()))
        XCTAssertThrowsError(try book.append(billPage(51...51, total: 51, revision: "second").decode()))
        try book.append(billPage(51...51, total: 51).decode())
        XCTAssertEqual(book.items.count, 51)
        XCTAssertNil(book.nextCursor)
        api.page = billPage()
        await store.next()
        XCTAssertEqual(store.book?.items.count, 1)
        XCTAssertNil(store.book?.nextCursor)
        XCTAssertEqual(api.reads, ["/accounts", "/categories", "/transactions", "/transactions", "/accounts", "/categories", "/transactions"])
        XCTAssertNotNil(store.notice)
    }

    @MainActor func testSessionClearDuringPaginationDropsSnapshotAndDoesNotRestart() async throws {
        let api = BillFixture(billScope())
        api.page = billPage(1...50, total: 51, cursor: "more")
        let (store, first) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: first, values: first.items.first?.fields))
        api.afterRead = { [weak api] in api?.clear() }
        await store.next()
        XCTAssertNil(store.book)
        XCTAssertNil(store.notice)
        XCTAssertNil(store.error)
        XCTAssertFalse(store.busy)
        XCTAssertFalse(store.writable)
        await store.refresh()
        await store.confirm(add)
        XCTAssertEqual(api.reads, ["/accounts", "/categories", "/transactions", "/transactions"])
        XCTAssertTrue(api.writes.isEmpty)
    }

    @MainActor func testCloseDuringWriteRequiresReceiptEvenForSameSelection() async throws {
        let api = BillFixture(billScope())
        let (store, first) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: first, values: first.items.first?.fields))
        api.afterSend = { [weak store] in store?.close() }
        await store.confirm(add)
        XCTAssertNil(store.book)
        XCTAssertNil(store.notice)
        XCTAssertFalse(api.billReceipts.sending(in: api.current))
        XCTAssertEqual(api.billReceipts.pending(in: api.current), add.ticket)
        XCTAssertEqual(api.reads.count, 3)

        await store.open()
        XCTAssertFalse(store.writable)
        api.receipt = .success(billReceipt(add.ticket, billResult(billItem())))
        api.afterRead = { [weak store] in store?.close() }
        await store.check(add.ticket)
        XCTAssertNil(store.book)
        XCTAssertNil(store.notice)
        XCTAssertEqual(api.billReceipts.pending(in: api.current), add.ticket)
        api.afterRead = nil
        await store.open()
        await store.check(add.ticket)
        XCTAssertTrue(store.writable)
        XCTAssertEqual(api.writes, [add.ticket.operationId])
        api.clear()
        XCTAssertNil(store.book)
        XCTAssertNil(store.notice)
    }

    @MainActor func testClearingAfterMissingReceiptRequiresNewReviewBeforeAcknowledgement() async throws {
        let api = BillFixture(billScope())
        let (store, first) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: first, values: first.items.first?.fields))
        api.submit = .failure(APIError.invalidResponse)
        await store.confirm(add)
        api.receipt = .failure(APIError(status: 404, code: "NOT_FOUND", message: "missing"))
        await store.check(add.ticket)
        XCTAssertNotNil(store.book)
        XCTAssertEqual(store.missingReceipt, add.ticket)
        api.clear()
        XCTAssertNil(store.book)
        XCTAssertNil(store.missingReceipt)
        XCTAssertNil(store.notice)
        await store.open()
        store.acknowledgeReview(add.ticket)
        XCTAssertFalse(store.writable)
        XCTAssertEqual(api.billReceipts.pending(in: api.current), add.ticket)
        XCTAssertEqual(api.writes, [add.ticket.operationId])
    }

    @MainActor func testChecksOriginalReceiptAfterResponseLossWithoutSendingAgain() async throws {
        let api = BillFixture(billScope(.editor))
        let (store, book) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: book, values: book.items.first?.fields))
        let ticket = add.ticket
        api.submit = .failure(APIError(status: 0, code: "TIMEOUT", message: "timeout"))
        api.afterSend = { [weak api] in api?.current = billScope(.editor, space: UUID().uuidString) }
        await store.confirm(add)
        XCTAssertNil(store.book)
        XCTAssertNil(store.notice)
        XCTAssertNil(api.billReceipts.pending(in: api.current))
        api.current = billScope(.editor)
        api.billReceipts.retainAuthorized([api.current])
        let (newPage, _) = try await api.loaded()
        XCTAssertFalse(newPage.writable)
        XCTAssertEqual(api.billReceipts.pending(in: api.current), ticket)
        await newPage.confirm(add)
        api.receipt = .failure(APIError(status: 404, code: "NOT_FOUND", message: "missing"))
        await newPage.check(ticket)
        XCTAssertEqual(newPage.missingReceipt, ticket)
        XCTAssertFalse(newPage.writable)
        api.receipt = .success(billReceipt(ticket, billResult(billItem())))
        await newPage.check(ticket)
        XCTAssertTrue(newPage.writable)
        XCTAssertNil(api.billReceipts.pending(in: api.current))
        XCTAssertEqual(api.writes, [ticket.operationId])
        XCTAssertEqual(api.reads.filter { $0 == "/operations/" + ticket.operationId }.count, 2)
    }

    @MainActor func testOnlyOriginalGrantCanReconcileAndRevocationClearsUnknownResult() async throws {
        let api = BillFixture(billScope())
        let (store, book) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: book, values: book.items.first?.fields))
        api.submit = .success(billResult(billItem(amount: 12)))
        await store.confirm(add)
        XCTAssertEqual(api.billReceipts.pending(in: api.current), add.ticket)
        for other in [billScope(user: UUID().uuidString), billScope(space: UUID().uuidString),
                      billScope(grant: UUID().uuidString), billScope(.viewer)] {
            XCTAssertNil(api.billReceipts.pending(in: other))
        }
        api.billReceipts.revoke(billScope(space: UUID().uuidString))
        XCTAssertEqual(api.billReceipts.pending(in: api.current), add.ticket)
        api.billReceipts.retainAuthorized([billScope(grant: UUID().uuidString)])
        XCTAssertNil(api.billReceipts.pending(in: api.current))
        await store.check(add.ticket)
        XCTAssertEqual(api.reads.count, 3)
    }

    @MainActor func testCancellationPreservesOriginalTicketAndRevokeOnlyClearsOneSpace() async throws {
        let first = billScope()
        let other = billScope(space: UUID().uuidString.lowercased(), grant: UUID().uuidString.lowercased())
        let api = BillFixture(first)
        let (store, book) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: book, values: book.items.first?.fields))
        // Cancel after dispatch. Even if the response arrives it is no longer safe for the old page to consume it.
        api.afterSend = { withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { @MainActor in await store.confirm(add) }
        await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertNil(store.notice)
        XCTAssertFalse(api.billReceipts.sending(in: first))
        XCTAssertEqual(api.billReceipts.pending(in: first), add.ticket)

        api.afterSend = nil
        api.current = other
        api.submit = .failure(APIError(status: 0, code: "OFFLINE", message: "offline"))
        let (otherStore, otherBook) = try await api.loaded()
        let second = try XCTUnwrap(FamilyBillChange(book: otherBook, values: otherBook.items.first?.fields))
        await otherStore.confirm(second)
        XCTAssertEqual(api.billReceipts.pending(in: other), second.ticket)
        api.billReceipts.revoke(other)
        XCTAssertNil(api.billReceipts.pending(in: other))

        api.current = billScope()
        api.billReceipts.retainAuthorized([api.current])
        let (newPage, _) = try await api.loaded()
        XCTAssertFalse(newPage.writable)
        XCTAssertEqual(api.billReceipts.pending(in: api.current), add.ticket)
        api.receipt = .success(billReceipt(add.ticket, billResult(billItem())))
        await newPage.check(add.ticket)
        XCTAssertTrue(newPage.writable)
        XCTAssertEqual(api.reads.filter { $0.hasPrefix("/operations/") }, ["/operations/" + add.ticket.operationId])
        XCTAssertEqual(api.writes, [add.ticket.operationId, second.ticket.operationId])
    }

    @MainActor func testMissingReceiptRequiresExplicitReviewAndCannotReplayPriorSnapshot() async throws {
        let api = BillFixture(billScope())
        let (store, book) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: book, values: book.items.first?.fields))
        api.submit = .failure(APIError.invalidResponse)
        await store.confirm(add)
        store.acknowledgeReview(add.ticket)
        XCTAssertNotNil(api.billReceipts.pending(in: api.current))
        api.receipt = .failure(APIError(status: 404, code: "NOT_FOUND", message: "missing"))
        await store.check(add.ticket)
        XCTAssertNotNil(store.book)
        XCTAssertFalse(store.writable)
        store.acknowledgeReview(add.ticket)
        XCTAssertTrue(store.writable)
        await store.confirm(add)
        XCTAssertEqual(api.writes, [add.ticket.operationId])
    }

    @MainActor func testDefinitiveConflictReloadsAndDoesNotRetry() async throws {
        let api = BillFixture(billScope())
        let (store, book) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: book, values: book.items.first?.fields))
        api.submit = .failure(APIError(status: 409, code: "SPACE_CONFLICT", message: "changed"))
        await store.confirm(add)
        XCTAssertNil(api.billReceipts.pending(in: api.current))
        XCTAssertNotEqual(book.id, store.book?.id)
        XCTAssertTrue(store.writable)
        XCTAssertNotNil(store.notice)
        await store.confirm(add)
        XCTAssertEqual(api.writes, [add.ticket.operationId])
    }

    @MainActor func testOriginalBodyVersionAndMethodAreRequiredForReceipt() async throws {
        let (_, book) = try await BillFixture(billScope()).loaded()
        let bill = try XCTUnwrap(book.items.first)
        var draft = FamilyBillDraft(book: book, original: bill)
        draft.amount = "1.23"
        let edit = try XCTUnwrap(FamilyBillChange(book: book, original: bill, values: try draft.values()))
        let remove = try XCTUnwrap(FamilyBillChange(book: book, original: bill, values: nil))
        let result = billResult(billItem(amount: 123, version: 10))
        let receipt = billReceipt(edit.ticket, result)
        XCTAssertTrue(edit.ticket.acceptsReceipt(receipt, in: book.scope))
        XCTAssertFalse(edit.ticket.acceptsReceipt(receipt, in: billScope(grant: UUID().uuidString)))
        XCTAssertFalse(edit.ticket.accepts(billResult(billItem(amount: 123)), in: book.scope))
        XCTAssertFalse(edit.ticket.accepts(billResult(billItem(2, amount: 123, version: 10)), in: book.scope))
        XCTAssertFalse(remove.ticket.acceptsReceipt(receipt, in: book.scope))
        let deleted = billResult(["id": .string(bill.id), "deleted": .bool(true)])
        XCTAssertTrue(remove.ticket.acceptsReceipt(billReceipt(remove.ticket, deleted), in: book.scope))
        XCTAssertFalse(remove.ticket.accepts(result, in: book.scope))
    }

    @MainActor func testConfirmedSnapshotCannotBeReusedOrAppliedAfterRefresh() async throws {
        let api = BillFixture(billScope())
        let (store, book) = try await api.loaded()
        let add = try XCTUnwrap(FamilyBillChange(book: book, values: book.items.first?.fields))
        await store.confirm(add)
        await store.confirm(add)
        XCTAssertTrue(store.writable)
        XCTAssertEqual(api.writes, [add.ticket.operationId])
        let updated = try XCTUnwrap(store.book)
        let next = try XCTUnwrap(FamilyBillChange(book: updated, values: updated.items.first?.fields))
        await store.refresh()
        await store.confirm(next)
        XCTAssertEqual(api.writes.count, 1)
        api.afterRead = { [weak api] in api?.current = billScope() }
        await store.refresh()
        XCTAssertNil(store.book)
        XCTAssertNil(store.error)
    }
}
