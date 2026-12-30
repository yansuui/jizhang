import Foundation
import XCTest
@testable import Jizhang

final class LedgerCreditCardTests: LedgerBillTestCase {
    static let configured = """
    {"accountId":"card","name":"日常信用卡","updatedAt":83,"disabled":false,"revision":1,
     "settings":{"statementDay":25,"dueDay":10,"reminderDays":3},
     "summary":{"nextStatementDate":"2026-10-25","nextDueDate":"2026-11-10","reminder":"2026-09-25",
       "dueCents":3000,"overdueCents":0,"openingDueCents":0,"unbilledCents":2000,"creditCents":0,
       "futureCount":0,"futureNetCents":0,"balanceCents":-5000,
       "statements":[{"statementDate":"2026-09-25","dueDate":"2026-10-10","daysUntilDue":2,
         "billedCents":10000,"paidCents":4000,"refundCents":3000,"otherCreditCents":0,"remainingCents":3000}]}}
    """
    static let unconfigured = """
    {"accountId":"card","name":"日常信用卡","updatedAt":83,"disabled":false,"revision":0,"settings":null,"summary":null}
    """
    static let options = """
    {"userId":"fixture","operationVersion":1,"transferOperationVersion":1,"categories":[],
     "accounts":[{"id":"card","name":"日常信用卡","type":2,"isBuiltin":false,"updatedAt":83},
                 {"id":"cash","name":"现金","type":0,"isBuiltin":true,"updatedAt":42},
                 {"id":"other","name":"其他","type":1,"isBuiltin":false,"updatedAt":19}]}
    """

    static func page(_ items: String = configured) -> String {
        #"{"calculatedAt":1791432000000,"timeZone":"Asia/Shanghai","items":["# + items + "]}"
    }

    private func card(_ json: String = configured) throws -> LedgerCreditCard {
        try JSONDecoder().decode(LedgerCreditCard.self, from: Data(json.utf8))
    }

    func testValidatesSettlementAmountsReminderAndNonexistentCalendarDays() throws {
        let loaded = try card()
        XCTAssertTrue(loaded.valid)
        XCTAssertTrue(try card(Self.unconfigured).valid)
        XCTAssertEqual(loaded.summary?.oldestUnpaid?.status, "距还款日 2 天")
        for pair in [("2026-09-25", "2026-09-31"), ("-5000", "-4999"), ("10000", "10001"),
                     (#""dueCents":3000"#, #""dueCents":2999"#), (#""paidCents":4000"#, #""paidCents":-4000"#),
                     (#""reminderDays":3"#, #""reminderDays":null"#), (#""revision":1"#, #""revision":0"#)] {
            XCTAssertFalse(try card(Self.configured.replacingOccurrences(of: pair.0, with: pair.1)).valid)
        }
        var settings = try XCTUnwrap(loaded.settings)
        settings.reminderDays = nil
        XCTAssertEqual(settings.body(for: loaded).objectValue?["reminderDays"], .null)
        settings.dueDay = 32
        XCTAssertFalse(settings.valid)
    }

    @MainActor func testAccountScopedReadsAndUpgradeMessage() async throws {
        let api = try api()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.httpMethod, "GET")
            XCTAssertEqual($0.url?.path, "/api/v1/accounts/credit-cards")
            XCTAssertEqual($0.url?.query, "accountId=card")
            return try Self.respond($0, Self.page())
        }
        let page = try await LedgerCreditCards.load(api: api, accountID: "card")
        XCTAssertEqual(page.items.first?.id, "card")
        for json in [Self.page(""), Self.page(Self.configured + "," + Self.configured),
                     Self.page().replacingOccurrences(of: #""daysUntilDue":2"#, with: #""daysUntilDue":1"#),
                     Self.page().replacingOccurrences(of: #""card""#, with: #""other""#)] {
            CoreMockURLProtocol.setHandler { try Self.respond($0, json) }
            do {
                _ = try await LedgerCreditCards.load(api: api, accountID: "card")
                XCTFail("A single matching card is required")
            } catch { XCTAssertEqual(error as? APIError, APIError.invalidResponse) }
        }
        CoreMockURLProtocol.setHandler { try Self.respond($0, "{}", status: 404) }
        do {
            _ = try await LedgerCreditCards.load(api: api)
            XCTFail("Expected an upgrade message")
        } catch { XCTAssertTrue(error.localizedDescription.contains("升级")) }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testSavingSettingsChecksBothVersionsAndNotifiesOnlyOnce() async throws {
        let api = try api()
        let other = try self.api(user: "other")
        defer { api.invalidate(); other.invalidate() }
        let store = LedgerCardSettingsStore(api: api, card: try card(Self.unconfigured))
        var puts = 0
        CoreMockURLProtocol.setHandler { request in
            puts += 1
            XCTAssertEqual(request.url?.path, "/api/v1/accounts/card/credit-card")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(try Self.body(request), .object(["expectedUpdatedAt": .integer(83), "expectedRevision": .integer(0),
                "statementDay": .integer(25), "dueDay": .integer(10), "reminderDays": .integer(3)]))
            return try Self.respond(request, Self.configured)
        }
        let denied = await store.save(api: other)
        let saved = await store.save(api: api)
        let repeatSave = await store.save(api: api)
        XCTAssertFalse(denied)
        XCTAssertTrue(saved)
        XCTAssertFalse(repeatSave)
        XCTAssertEqual(puts, 1)
        XCTAssertEqual(api.ledgerRevision, 1)
        XCTAssertEqual(other.ledgerRevision, 0)
    }

    @MainActor func testStaleTimedOutAndMismatchedSavesFreezeUntilReload() async throws {
        let api = try api()
        defer { api.invalidate() }
        for status in [409, 408, 200] {
            let store = LedgerCardSettingsStore(api: api, card: try card(Self.unconfigured))
            var puts = 0
            CoreMockURLProtocol.setHandler {
                puts += 1
                if status == 408 { throw URLError(.timedOut) }
                return try Self.respond($0, Self.configured.replacingOccurrences(of: #""revision":1"#, with: #""revision":2"#), status: status)
            }
            let first = await store.save(api: api)
            let second = await store.save(api: api)
            XCTAssertFalse(first || second)
            XCTAssertTrue(store.locked)
            XCTAssertNotNil(store.error)
            XCTAssertEqual(puts, 1)
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testPaymentWaitsForExplicitSourceAndAmountThenUsesOneOrdinaryTransfer() async throws {
        let api = try api()
        defer { api.invalidate() }
        let target = LedgerCardRepayment(api: api, card: try card())
        let editor = LedgerTransferEditorStore(repayment: target)
        let mutation = try XCTUnwrap(api.offlineBills?.transfers)
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.path, "/api/v1/offline/bill-options")
                return try Self.respond(request, Self.options)
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/offline/transfers")
            posts += 1
            let body = try Self.body(request)
            XCTAssertEqual(body["fromAccountId"], .string("cash"))
            XCTAssertEqual(body["toAccountId"], .string("card"))
            XCTAssertEqual(body["expectedToAccountUpdatedAt"], .integer(83))
            XCTAssertEqual(body["amountCents"], .integer(1500))
            return try Self.respond(request, LedgerOfflineTransferTests.result(body), status: 201)
        }
        await editor.load(api: api)
        XCTAssertTrue(editor.ready)
        XCTAssertEqual(editor.draft.toAccountId, "card")
        XCTAssertEqual(editor.draft.fromAccountId, "")
        XCTAssertEqual(editor.draft.amount, "")
        let invalid = await editor.save(api: api, mutation: mutation)
        XCTAssertFalse(invalid)
        XCTAssertEqual(posts, 0)
        editor.draft.fromAccountId = "cash"
        editor.draft.amount = "15.00"
        editor.draft.toAccountId = "other"
        let changed = await editor.save(api: api, mutation: mutation)
        XCTAssertFalse(changed)
        XCTAssertFalse(editor.saveDraft(api: api))
        editor.draft.toAccountId = "card"
        let saved = await editor.save(api: api, mutation: mutation)
        let repeated = await editor.save(api: api, mutation: mutation)
        XCTAssertTrue(saved, editor.error ?? "")
        XCTAssertFalse(repeated)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testChangedCardMustNeverFallBackToAnotherDestinationOrSession() async throws {
        let api = try api()
        let other = try self.api(user: "other")
        defer { api.invalidate(); other.invalidate() }
        let target = LedgerCardRepayment(api: api, card: try card())
        for pair in [("83", "84"), (#""type":2"#, #""type":1"#), (#""card""#, #""new""#)] {
            var reads = 0
            CoreMockURLProtocol.setHandler {
                reads += 1
                return try Self.respond($0, Self.options.replacingOccurrences(of: pair.0, with: pair.1))
            }
            let editor = LedgerTransferEditorStore(repayment: target)
            await editor.load(api: other)
            XCTAssertFalse(editor.ready)
            XCTAssertEqual(reads, 0)
            await editor.load(api: api)
            XCTAssertFalse(editor.ready)
            XCTAssertFalse(editor.canSaveDraft)
            XCTAssertEqual(editor.draft.toAccountId, "card")
            XCTAssertEqual(reads, 1)
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
