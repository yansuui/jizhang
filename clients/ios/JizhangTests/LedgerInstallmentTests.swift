import Foundation
import XCTest
@testable import Jizhang

final class LedgerInstallmentTests: LedgerBillTestCase {
    static let page = """
    {"userId":"fixture","calculatedAt":1791432000000,"categories":[{"id":"other","name":"其他"}],
     "items":[{"id":"plan","purchaseId":"purchase","accountId":"card","accountName":"示例卡","accountUpdatedAt":42,
        "note":"示例消费","disabled":false,"excludedRefund":false,"date":1790000000000,
        "principalCents":10001,"feeCents":5,"periods":3,"paidCents":3333,"paidFeeCents":1,
        "refundCents":100,"returnedCents":100,"remainingCents":6568,"remainingFeeCents":4,"dueCents":6572,
        "status":"open","revision":1,"payments":[{"revision":1,"planId":"plan","date":1791000000000,
        "transferId":"first","fromAccountName":"现金","feeTransactionId":"bill","principalCents":3333,"feeCents":1}],
        "installments":[
          {"number":1,"statementDate":"2026-09-25","dueDate":"2026-10-10","principalCents":3333,"feeCents":1,
           "paidCents":3333,"returnedCents":0,"remainingCents":0,"dueCents":0,"status":"paid"},
          {"number":2,"statementDate":"2026-10-25","dueDate":"2026-11-10","principalCents":3334,"feeCents":2,
           "paidCents":0,"returnedCents":0,"remainingCents":3334,"dueCents":3336,"status":"open"},
          {"number":3,"statementDate":"2026-11-25","dueDate":"2026-12-10","principalCents":3334,"feeCents":2,
           "paidCents":0,"returnedCents":100,"remainingCents":3234,"dueCents":3236,"status":"open"}]}]}
    """
    private func decode(_ text: String = page) throws -> LedgerInstallmentBook {
        try JSONDecoder().decode(LedgerInstallmentBook.self, from: Data(text.utf8))
    }

    private func source(available: Int64 = 10001) -> InstallmentSource {
        InstallmentSource(id: "source", accountId: "card", accountName: "示例卡", note: "",
                          originId: "cash", originName: "现金", amountCents: 10001, availableCents: available, date: 1791000000000,
                          updatedAt: 19, accountUpdatedAt: 42, cardRevision: 7)
    }

    func testScheduleMatchesPaymentsRefundAndRemainingFees() throws {
        XCTAssertTrue(try decode().valid)
        for pair in [("6572", "6571"), ("6568", "6569"), ("2026-11-10", "2026-11-31"),
                     ("3336", "3334"), ("3234", "-1"), (#""status":"paid""#, #""status":"overdue""#),
                     (#""periods":3"#, #""periods":2"#), (#""planId":"plan""#, #""planId":"other""#),
                     (#""feeTransactionId":"bill""#, #""feeTransactionId":null"#)] {
            let changed = Self.page.replacingOccurrences(of: pair.0, with: pair.1)
            XCTAssertFalse(try decode(changed).valid)
        }
    }

    func testCreateRequiresValidTermsAndFreezesVersions() throws {
        let book = try decode()
        var draft = LedgerInstallmentDraft(action: .create, periods: 3, fee: "0.05", source: source())
        let write = try draft.write(book: book, plan: nil)
        XCTAssertEqual(write.body["source"]["cardRevision"], .integer(7))
        XCTAssertEqual(write.body["source"]["accountUpdatedAt"], .integer(42))
        XCTAssertEqual(write.body["feeCents"], .integer(5))
        XCTAssertEqual(write.path, "/installments")
        draft.periods = 1
        XCTAssertThrowsError(try draft.write(book: book, plan: nil))
        draft.periods = 61
        XCTAssertThrowsError(try draft.write(book: book, plan: nil))
        draft.periods = 3
        draft.source = nil
        XCTAssertThrowsError(try draft.write(book: book, plan: nil))
    }

    func testMatchingAndSettlementUseOnlyAvailableTransferAndExplicitFees() throws {
        let book = try decode()
        let plan = try XCTUnwrap(book.items.first)
        var draft = LedgerInstallmentDraft(action: .pay, fee: "0.02", source: source(available: 3336))
        XCTAssertThrowsError(try draft.write(book: book, plan: plan))
        draft.categoryID = "other"
        let pay = try draft.write(book: book, plan: plan)
        XCTAssertEqual(pay.body["principalCents"], .integer(3334))
        XCTAssertEqual(pay.body["feeCents"], .integer(2))
        XCTAssertEqual(pay.body["expectedRevision"], .integer(1))
        XCTAssertEqual(pay.body["expectedRefundCents"], .integer(100))
        draft.source = source(available: 3335)
        XCTAssertThrowsError(try draft.write(book: book, plan: plan))
        let close = try LedgerInstallmentDraft(action: .settle, source: source()).write(book: book, plan: plan)
        XCTAssertEqual(close.body["principalCents"], .integer(6568))
        XCTAssertEqual(close.body["feeCents"], .integer(0))
        XCTAssertEqual(close.path, "/installments/plan/actions")
        let cancel = try LedgerInstallmentDraft(action: .cancel).write(book: book, plan: plan)
        XCTAssertNil(cancel.body.objectValue?["source"])
        XCTAssertEqual(cancel.body["action"], .string("cancel"))
    }

    @MainActor func testTransferEditorTargetsOriginalCardAndSession() throws {
        let api = try api()
        defer { api.invalidate() }
        let plan = try XCTUnwrap(decode().items.first)
        let target = LedgerCardRepayment(api: api, installment: plan)
        XCTAssertEqual(target.owner, api.identity)
        XCTAssertEqual(target.id, plan.accountId)
        XCTAssertEqual(target.updatedAt, plan.accountUpdatedAt)
        XCTAssertEqual(LedgerTransferEditorStore(repayment: target).draft.toAccountId, "card")
    }

    @MainActor func testWrongAccountOrCardOnOptionsRejected() async throws {
        let api = try api()
        defer { api.invalidate() }
        let book = try decode()
        let sourceText = String(decoding: try JSONEncoder().encode(source()), as: UTF8.self)
        let options = """
        {"userId":"fixture","planId":"plan","offset":0,"hasMore":false,"items":[\(sourceText)]}
        """
        for pair in [("fixture", "other"), (#""card""#, #""other""#), (#""plan""#, #""different""#)] {
            let invalid = options.replacingOccurrences(of: pair.0, with: pair.1)
            CoreMockURLProtocol.setHandler { request in try Self.respond(request, invalid) }
            do {
                _ = try await InstallmentOptions.load(api: api, user: book.userId, plan: book.items.first, offset: 0)
                XCTFail("Wrong source accepted")
            } catch LedgerDataError.invalidResponse { }
        }
    }

    @MainActor func testLostResponseRecoveredWithoutSecondWriteOrLeakingAcrossBooks() async throws {
        let book = try decode()
        let write = try LedgerInstallmentDraft(action: .settle, source: source()).write(book: book, plan: book.items.first)
        let first = try api()
        let store = LedgerInstallmentStore(api: first)
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/installments" { return try Self.respond(request, Self.page) }
            if request.httpMethod == "POST" {
                posts += 1
                XCTAssertEqual(try Self.body(request), write.body)
            }
            throw URLError(.timedOut)
        }
        await store.load()
        await store.confirm(write)
        XCTAssertEqual(store.pending, write)
        XCTAssertNil(try first.offlineBills?.loanCheckpoint(api: first, for: book.userId))
        first.invalidate()
        let other = try api(user: "other")
        defer { other.invalidate() }
        XCTAssertNil(try other.offlineBills?.onlineCheckpoint(LedgerInstallmentWrite.self, api: other, for: "other"))
        let second = try api()
        defer { second.invalidate() }
        let recovered = LedgerInstallmentStore(api: second)
        let response: JSONValue = .object(["request": write.body, "planId": .string("plan"), "feeTransactionId": .null])
        let receipt: JSONValue = .object(["operationId": .string(write.operationID), "response": response,
            "method": .string("POST"), "resource": .string("/api/v1" + write.path), "statusCode": .integer(201)])
        XCTAssertFalse(write.matches(.object(["request": write.body, "planId": .string("other"), "feeTransactionId": .null])))
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/installments" { return try Self.respond(request, Self.page) }
            XCTAssertEqual(request.url?.lastPathComponent, write.operationID)
            return try Self.respond(request, String(decoding: try JSONEncoder().encode(receipt), as: UTF8.self))
        }
        await recovered.load()
        XCTAssertTrue(recovered.writable)
        XCTAssertNil(recovered.pending)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(second.ledgerRevision, 1)
    }
}
