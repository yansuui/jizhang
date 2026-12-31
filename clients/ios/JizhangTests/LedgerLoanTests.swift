import Foundation
import XCTest
@testable import Jizhang

final class LedgerLoanTests: LedgerBillTestCase {
    static let page = """
    {"userId":"fixture","calculatedAt":1791432000000,"receivableCents":0,"payableCents":70000,
     "accounts":[{"id":"cash","name":"现金","updatedAt":42}],
     "categories":[{"id":"other","type":0,"name":"其他"},{"id":"income","type":1,"name":"其他收入"}],
     "items":[{"id":"example","counterparty":"示例甲","direction":"borrow","status":"overdue",
       "accountId":"cash","accountName":"现金","principalCents":100000,"date":1790000000000,
       "remainingCents":70000,"repaidCents":30000,"interestCents":2000,"revision":1,"dueDay":"2026-10-05",
       "repayments":[{"id":"first","loanId":"example","accountId":"cash","accountName":"现金",
         "date":1791000000000,"principalCents":30000,"interestCents":2000,"interestTransactionId":"bill"}]}]}
    """

    private func decode(_ page: String = page) throws -> LedgerLoanBook {
        try JSONDecoder().decode(LedgerLoanBook.self, from: Data(page.utf8))
    }

    private func write() throws -> LedgerLoanWrite {
        let book = try decode()
        return try LedgerLoanDraft(accountID: "cash", principal: "700", interest: "1.23", categoryID: "other",
                                   date: Date(timeIntervalSince1970: 1791432000)).write(book: book, loan: book.items.first)
    }

    private static func reply(_ write: LedgerLoanWrite, receipt: Bool) throws -> String {
        let response: JSONValue = .object(["loanId": .string("example"), "entryId": .string("second"),
                                           "interestTransactionId": .string("bill2"), "request": write.body])
        let result: JSONValue = receipt ? .object(["operationId": .string(write.operationID), "method": .string("POST"),
            "resource": .string("/api/v1" + write.path), "statusCode": .integer(201), "response": response]) : response
        return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
    }

    func testLoanSummaryMustMatchRepaymentsAndDueDay() throws {
        XCTAssertTrue(try decode().valid)
        for pair in [("70000", "71000"), ("30000", "29999"), ("overdue", "open"),
                     ("2026-10-05", "2026-09-31"), (#""revision":1"#, #""revision":0"#),
                     (#""loanId":"example""#, #""loanId":"other""#), (#""bill""#, "null")] {
            XCTAssertFalse(try decode(Self.page.replacingOccurrences(of: pair.0, with: pair.1)).valid)
        }
    }

    func testNewLoanUsesAccountVersionBeijingDayAndDistinctOperationIDs() throws {
        let book = try decode()
        let date = Date(timeIntervalSince1970: 1790000000)
        var draft = LedgerLoanDraft(direction: .lend, counterparty: " 示例乙 ", accountID: "cash", principal: "500.01",
                                    date: date, hasDueDay: true, due: Date(timeIntervalSince1970: 1791475200))
        let first = try draft.write(book: book, loan: nil)
        XCTAssertEqual(first.path, "/loans")
        XCTAssertEqual(first.body["counterparty"], .string("示例乙"))
        XCTAssertEqual(first.body["direction"], .string("lend"))
        XCTAssertEqual(first.body["principalCents"], .integer(50001))
        XCTAssertEqual(first.body["dueDay"], .string("2026-10-09"))
        XCTAssertEqual(first.body["expectedAccountUpdatedAt"], .integer(42))
        XCTAssertNotEqual(try draft.write(book: book, loan: nil).id, first.id)
        draft.due = date.addingTimeInterval(-86400)
        XCTAssertThrowsError(try draft.write(book: book, loan: nil))
        draft.hasDueDay = false
        draft.principal = "0"
        XCTAssertThrowsError(try draft.write(book: book, loan: nil))
    }

    func testPaymentRejectsExcessWrongDirectionAndBackdating() throws {
        let book = try decode()
        let loan = try XCTUnwrap(book.items.first)
        var draft = LedgerLoanDraft(accountID: "cash", principal: "700.01", date: Date(timeIntervalSince1970: 1791432000))
        XCTAssertThrowsError(try draft.write(book: book, loan: loan))
        draft.principal = ""
        draft.interest = "0.01"
        draft.categoryID = "income"
        XCTAssertThrowsError(try draft.write(book: book, loan: loan))
        draft.categoryID = "other"
        let row = try draft.write(book: book, loan: loan)
        XCTAssertEqual(row.body["expectedRevision"], .integer(1))
        XCTAssertEqual(row.body["principalCents"], .integer(0))
        XCTAssertEqual(row.body["interestCents"], .integer(1))
        draft.date = Date(timeIntervalSince1970: 1790000000)
        XCTAssertThrowsError(try draft.write(book: book, loan: loan))
    }

    @MainActor func testLostResponsePersistsAcrossRestartAndOnlyReadsMatchingReceipt() async throws {
        let write = try write()
        let first = try api()
        let store = LedgerLoanStore(api: first)
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/loans" { return try Self.respond(request, Self.page) }
            if request.httpMethod == "POST" {
                posts += 1
                XCTAssertEqual(try Self.body(request), write.body)
            }
            throw URLError(.timedOut)
        }
        await store.load()
        await store.confirm(write)
        XCTAssertEqual(store.pending, write)
        XCTAssertFalse(store.writable)
        first.invalidate()
        let other = try api(user: "other")
        defer { other.invalidate() }
        let second = try api()
        defer { second.invalidate() }
        XCTAssertNil(try other.offlineBills?.loanCheckpoint(api: other, for: "other"))
        let recovered = LedgerLoanStore(api: second)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/loans" { return try Self.respond(request, Self.page) }
            XCTAssertEqual(request.url?.lastPathComponent, write.operationID)
            return try Self.respond(request, Self.reply(write, receipt: true))
        }
        await recovered.load()
        XCTAssertTrue(recovered.writable)
        XCTAssertNil(recovered.pending)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(second.ledgerRevision, 1)
    }

    @MainActor func testRetryUsesSameFrozenRequestAndRequiresSecondLookup() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerLoanStore(api: api)
        let write = try write()
        var methods: [String] = []
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/loans" { return try Self.respond(request, Self.page) }
            methods.append(request.httpMethod ?? "")
            if request.httpMethod == "GET" { return try Self.respond(request, "{}", status: 404) }
            XCTAssertEqual(try Self.body(request), write.body)
            if methods.count == 1 { throw URLError(.notConnectedToInternet) }
            return try Self.respond(request, Self.reply(write, receipt: false), status: 201)
        }
        await store.load()
        await store.confirm(write)
        XCTAssertTrue(store.canRetry)
        await store.load(retry: true)
        XCTAssertEqual(methods, ["POST", "GET", "GET", "POST"])
        XCTAssertTrue(store.writable)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testMismatchedReceiptKeepsConfirmationFrozen() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerLoanStore(api: api)
        let write = try write()
        let incorrect = try Self.reply(write, receipt: true).replacingOccurrences(of: "70000", with: "70001")
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/loans" { return try Self.respond(request, Self.page) }
            if request.httpMethod == "POST" { throw URLError(.timedOut) }
            return try Self.respond(request, incorrect)
        }
        await store.load()
        await store.confirm(write)
        XCTAssertEqual(store.pending, write)
        XCTAssertFalse(store.canRetry)
        XCTAssertFalse(store.writable)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testConflictAndOldServerNeverPostAutomatically() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerLoanStore(api: api)
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, Self.page) }
            return try Self.respond(request, #"{"error":{"code":"CONFLICT","message":"fixture"}}"#, status: 409)
        }
        await store.load()
        await store.confirm(try write())
        XCTAssertNil(store.pending)
        XCTAssertFalse(store.writable)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return try Self.respond(request, "{}", status: 404)
        }
        await store.load()
        XCTAssertTrue(store.notice?.contains("升级") == true)
        XCTAssertFalse(store.writable)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
