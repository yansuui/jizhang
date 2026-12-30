import Foundation
import XCTest
@testable import Jizhang

final class LedgerOfflineEditTests: LedgerBillTestCase {
    static let editOptions = choices.replacingOccurrences(of: #""operationVersion":1"#,
                                                          with: #""operationVersion":1,"editOperationVersion":1"#)
    static let detail = """
    {"id":"bill","type":0,"amountCents":1350,"categoryId":"food","accountId":"cash","date":1797307200123,
     "note":"原备注","tags":["周末","早餐"],"isRefund":false,"fundPurpose":"joy","fundPurposeRevision":2,"updatedAt":5,
     "offlineEdit":{"transactionId":"bill","userId":"fixture","transactionToken":"fixture-token",
                    "fundPurposeRevision":2,"revision":"original","ordinary":true}}
    """

    static func bill(_ json: String = detail) throws -> LedgerTransaction {
        try JSONDecoder().decode(LedgerTransaction.self, from: Data(json.utf8))
    }

    static func online(detail: String = detail, options: String = editOptions) {
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/offline/bill-options" { return try respond(request, options) }
            XCTAssertEqual(request.url?.path, "/api/v1/transactions/bill")
            XCTAssertEqual(request.url?.query, "offlineEdit=1")
            return try respond(request, detail)
        }
    }

    static func offline() {
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
    }

    static func success(_ request: JSONValue, receipt: Bool = false) throws -> JSONValue {
        var row = try XCTUnwrap(request.objectValue)
        row["id"] = .string("bill")
        row["updatedAt"] = .integer(7)
        row["fundPurposeRevision"] = .integer(3)
        if !receipt { return .object(row) }
        return .object(["method": .string("PATCH"), "statusCode": .integer(200),
                        "resource": .string("/api/v1/offline/transactions/bill"),
                        "operationId": request["operationId"], "response": .object(row)])
    }

    static func json(_ value: JSONValue) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    @MainActor private func edit(_ api: APIClient) async throws -> LedgerTransactionEditorStore {
        Self.online()
        let editor = LedgerTransactionEditorStore(transaction: try Self.bill())
        await editor.load(api: api)
        XCTAssertTrue(editor.ready, editor.error ?? "")
        XCTAssertTrue(editor.isOfflineEdit)
        XCTAssertTrue(editor.canSaveDraft)
        XCTAssertFalse(editor.canUseTemplates(api: api))
        editor.draft.note = "本机修改"
        return editor
    }

    @MainActor func testViewedBillCanBeEditedOfflineAfterRestartWithoutCreatingOrSyncingADraft() async throws {
        let first = try api()
        let bills = try XCTUnwrap(first.offlineBills)
        Self.online()
        _ = try await bills.options(api: first)
        try bills.cacheViewedBill(Self.bill(), api: first)
        XCTAssertTrue(bills.items.isEmpty)
        first.invalidate()
        XCTAssertTrue(bills.recent.isEmpty)

        let next = try api()
        defer { next.invalidate() }
        Self.offline()
        let original = try XCTUnwrap(next.offlineBills?.recent.first)
        let editor = LedgerTransactionEditorStore(transaction: original)
        await editor.load(api: next)
        XCTAssertTrue(editor.ready, editor.error ?? "")
        XCTAssertEqual(editor.localSaveTitle, "确认同步")
        XCTAssertEqual(editor.availableModes, [.expense, .income])
        XCTAssertEqual(editor.draft.amount, "13.50")
        editor.selectMode(.refund)
        XCTAssertFalse(editor.draft.isRefund)
        editor.draft.amount = "16+"
        XCTAssertTrue(editor.saveDraft(api: next))
        let item = try XCTUnwrap(next.offlineBills?.items.first)
        XCTAssertEqual(item.original?.id, "bill")
        XCTAssertNil(item.request)
        Self.online()
        await next.offlineBills?.resume(api: next)
        XCTAssertEqual(next.offlineBills?.items.first?.status, .draft)
        XCTAssertEqual(next.ledgerRevision, 0)
        next.offlineBills?.forgetDetail("bill", api: next)
        XCTAssertEqual(next.offlineBills?.recent.count, 0)
        XCTAssertEqual(next.offlineBills?.items.first?.original?.id, "bill")
    }

    @MainActor func testQueuedEditFreezesOriginalVersionsAndUpdatesJustThatBillOnce() async throws {
        let first = try api()
        let entry = try await edit(first)
        XCTAssertTrue(entry.saveDraft(api: first))
        let id = try XCTUnwrap(first.offlineBills?.items.first?.id)
        first.invalidate()

        let offline = try api()
        Self.offline()
        let editor = LedgerTransactionEditorStore(localID: id)
        await editor.load(api: offline)
        XCTAssertTrue(editor.isOfflineEdit)
        XCTAssertFalse(editor.canUseTemplates(api: offline))
        XCTAssertEqual(editor.draft.note, "本机修改")
        editor.draft.amount = "16+0.03"
        editor.draft.purpose = .reserve
        _ = await editor.save(api: offline)
        let row = try XCTUnwrap(offline.offlineBills?.items.first)
        XCTAssertEqual(row.status, .queued)
        XCTAssertNotEqual(row.id, id)
        XCTAssertEqual(offline.ledgerRevision, 0)
        offline.invalidate()

        let next = try api()
        defer { next.invalidate() }
        let bills = try XCTUnwrap(next.offlineBills)
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, Self.editOptions) }
            writes += 1
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.url?.path, "/api/v1/offline/transactions/bill")
            let body = try Self.body(request)
            XCTAssertEqual(body, row.request)
            XCTAssertEqual(body["expectedUserId"], .string("fixture"))
            XCTAssertEqual(body["expectedUpdatedAt"], .integer(5))
            XCTAssertEqual(body["expectedEditRevision"], .string("original"))
            XCTAssertEqual(body["expectedTransactionToken"], .string("fixture-token"))
            XCTAssertEqual(body["expectedFundPurposeRevision"], .integer(2))
            XCTAssertEqual(body["expectedAccountUpdatedAt"], .integer(42))
            XCTAssertEqual(body["expectedCategoryUpdatedAt"], .integer(17))
            XCTAssertEqual(body["amountCents"], .integer(1603))
            XCTAssertEqual(body["date"], .integer(1797307200123))
            XCTAssertEqual(body["tags"], .array([.string("周末"), .string("早餐")]))
            return try Self.respond(request, Self.json(Self.success(body)))
        }
        await bills.resume(api: next)
        await bills.resume(api: next)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(bills.items.map(\.status), [.posted])
        XCTAssertEqual(bills.items.first?.transactionId, "bill")
        XCTAssertEqual(next.ledgerRevision, 1)
        XCTAssertTrue(bills.recent.isEmpty)
    }

    @MainActor func testLostResponseRestoresOnlyMatchingPatchReceiptEvenOnDowngrade() async throws {
        let first = try api()
        let editor = try await edit(first)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            throw URLError(.timedOut)
        }
        _ = await editor.save(api: first)
        let row = try XCTUnwrap(first.offlineBills?.items.first)
        XCTAssertEqual(row.status, .uncertain)
        XCTAssertThrowsError(try first.offlineBills?.remove(row.id, api: first))
        first.invalidate()

        let next = try api()
        defer { next.invalidate() }
        let bills = try XCTUnwrap(next.offlineBills)
        let valid = try Self.json(Self.success(XCTUnwrap(row.request), receipt: true))
        for (old, new) in [("PATCH", "POST"), (#""statusCode":200"#, #""statusCode":201"#), ("/transactions", "/wrong"),
                           (#""id":"bill""#, #""id":"other""#), ("本机修改", "错误"),
                           (#""fundPurposeRevision":3"#, #""fundPurposeRevision":1"#),
                           (row.id.uuidString.lowercased(), "other"), (#""updatedAt":7"#, #""updatedAt":5"#)] {
            let wrong = valid.replacingOccurrences(of: old, with: new)
            XCTAssertNotEqual(valid, wrong)
            XCTAssertThrowsError(try row.validatedReceipt(JSONDecoder().decode(JSONValue.self, from: Data(wrong.utf8))))
        }
        var reads = 0
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path.contains("/operations/") == true {
                reads += 1
                return try Self.respond(request, valid)
            }
            return try Self.respond(request)
        }
        await bills.resume(api: next)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(bills.items.first?.status, .posted)
        XCTAssertEqual(next.ledgerRevision, 1)
    }

    @MainActor func testRetryLooksUpFirstAndOldServerCannotReceiveQueuedOrUncertainEdit() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = try await edit(api)
        let bills = try XCTUnwrap(api.offlineBills)
        let options = try await bills.options(api: api).values
        let row = try bills.store(editor.draft, replacing: nil, options: options, confirmed: true, api: api,
                                  original: Self.bill())
        var supported = false
        var calls: [String] = []
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path.contains("/operations/") == true {
                calls.append("read")
                return try Self.respond(request, "{}", status: 404)
            }
            if request.httpMethod == "GET" {
                return try Self.respond(request, supported ? Self.editOptions : Self.choices)
            }
            XCTAssertTrue(supported)
            XCTAssertEqual(request.httpMethod, "PATCH")
            calls.append("write")
            let body = try Self.body(request)
            XCTAssertEqual(body, row.request)
            if calls.count == 1 { throw URLError(.networkConnectionLost) }
            return try Self.respond(request, Self.json(Self.success(body)))
        }
        await bills.resume(api: api)
        XCTAssertEqual(bills.items.first?.status, .queued)
        XCTAssertEqual(bills.notice, LedgerOfflineError.upgrade.localizedDescription)
        supported = true
        await bills.resume(api: api)
        XCTAssertEqual(bills.items.first?.status, .uncertain)
        supported = false
        await bills.resume(api: api, retryID: row.id)
        XCTAssertEqual(calls, ["write", "read"])
        supported = true
        await bills.resume(api: api)
        await bills.resume(api: api, retryID: row.id)
        XCTAssertEqual(calls, ["write", "read", "read", "read", "write"])
        XCTAssertEqual(bills.items.first?.status, .posted)
    }

    @MainActor func testConflictRequiresReviewAndRetainsOnlyUserChangesWithNewOperation() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = try await edit(api)
        CoreMockURLProtocol.setHandler { request in
            try Self.respond(request, #"{"error":{"code":"FINANCIAL_SOURCE_CHANGED"}}"#, status: 409)
        }
        _ = await editor.save(api: api)
        let bills = try XCTUnwrap(api.offlineBills)
        let failed = try XCTUnwrap(bills.items.first)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(api.ledgerRevision, 0)
        let review = LedgerTransactionEditorStore(localID: failed.id)
        Self.offline()
        await review.load(api: api)
        XCTAssertFalse(review.ready)
        XCTAssertEqual(review.error, LedgerOfflineError.reviewOnline.localizedDescription)
        Self.online(detail: Self.detail.replacingOccurrences(of: "原备注", with: "他端修改")
            .replacingOccurrences(of: "1350", with: "2000").replacingOccurrences(of: "original", with: "updated")
            .replacingOccurrences(of: "joy", with: "growth").replacingOccurrences(of: "Revision\":2", with: "Revision\":3"))
        await review.load(api: api)
        XCTAssertTrue(review.ready, review.error ?? "")
        XCTAssertEqual(review.draft.amount, "20.00")
        XCTAssertEqual(review.draft.note, "本机修改")
        XCTAssertEqual(review.draft.purpose, .growth)
        XCTAssertEqual(review.conflictSource?.note, "他端修改")
        XCTAssertEqual(bills.items.first?.id, failed.id)
        CoreMockURLProtocol.setHandler { request in
            let body = try Self.body(request)
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(body["expectedFundPurposeRevision"], .integer(3))
            XCTAssertEqual(body["expectedEditRevision"], .string("updated"))
            XCTAssertNotEqual(body["operationId"], failed.request?["operationId"])
            return try Self.respond(request, Self.json(Self.success(body)))
        }
        let success = await review.save(api: api)
        XCTAssertTrue(success)
        XCTAssertEqual(bills.items.map(\.status), [.posted])
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testDeletedOrReclassifiedOriginalAndOldServerNeverFallBackToCreate() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = try await edit(api)
        XCTAssertTrue(editor.saveDraft(api: api))
        let bills = try XCTUnwrap(api.offlineBills)
        let row = try XCTUnwrap(bills.items.first)
        for mode in ["deleted", "salary", "old", "wrong-user", "wrong-id"] {
            CoreMockURLProtocol.setHandler { request in
                XCTAssertEqual(request.httpMethod, "GET")
                if request.url?.path == "/api/v1/offline/bill-options" {
                    return try Self.respond(request, mode == "old" ? Self.choices : Self.editOptions)
                }
                if mode == "deleted" { return try Self.respond(request, "{}", status: 404) }
                let field = mode == "wrong-user" ? "fixture" : "bill"
                let detail = mode == "salary" ? Self.detail.replacingOccurrences(of: "true", with: "false")
                    : Self.detail.replacingOccurrences(of: field, with: "other")
                return try Self.respond(request, detail)
            }
            let saved = LedgerTransactionEditorStore(localID: row.id)
            await saved.load(api: api)
            XCTAssertFalse(saved.ready)
            XCTAssertFalse(saved.saveDraft(api: api))
            let result = await saved.save(api: api)
            XCTAssertFalse(result)
            XCTAssertEqual(bills.items.first?.id, row.id)
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testStalePickerVersionsRequireReselectionAndCannotChangeTarget() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = try await edit(api)
        XCTAssertTrue(editor.saveDraft(api: api))
        let bills = try XCTUnwrap(api.offlineBills)
        let row = try XCTUnwrap(bills.items.first)
        let options = try await bills.options(api: api).values
        XCTAssertThrowsError(try bills.store(row.draft, replacing: row.id, options: options, confirmed: true, api: api))
        XCTAssertThrowsError(try bills.store(row.draft, replacing: nil, options: options, confirmed: true, api: api,
                                             original: Self.bill()))
        Self.online(options: Self.editOptions.replacingOccurrences(of: "42", with: "43")
            .replacingOccurrences(of: "17", with: "18"))
        let changed = LedgerTransactionEditorStore(localID: row.id)
        await changed.load(api: api)
        XCTAssertTrue(changed.ready)
        XCTAssertTrue(changed.draft.categoryId.isEmpty)
        XCTAssertTrue(changed.draft.accountId.isEmpty)
        XCTAssertEqual(changed.draft.note, "本机修改")
        let submitted = await changed.save(api: api)
        XCTAssertFalse(submitted)
        XCTAssertEqual(bills.items.first?.id, row.id)
    }

    @MainActor func testRecentDetailsAreBoundedPrivateAndExcludeSpecialRecords() async throws {
        let api = try api()
        let bills = try XCTUnwrap(api.offlineBills)
        for index in 0...20 {
            let detail = Self.detail.replacingOccurrences(of: #""bill""#, with: "\"bill-\(index)\"")
            try bills.cacheViewedBill(Self.bill(detail), api: api)
        }
        XCTAssertEqual(bills.recent.count, 20)
        XCTAssertEqual(bills.recent.last?.id, "bill-1")
        try bills.cacheViewedBill(Self.bill(Self.detail.replacingOccurrences(of: "true", with: "false")), api: api)
        XCTAssertEqual(bills.recent.first?.id, "bill-20")
        XCTAssertThrowsError(try bills.cacheViewedBill(Self.bill(Self.detail.replacingOccurrences(of: "fixture", with: "other")), api: api))
        let other = try self.api(user: "other")
        let server = try self.api(port: ":9443")
        defer { other.invalidate(); server.invalidate() }
        XCTAssertTrue(other.offlineBills?.recent.isEmpty == true)
        XCTAssertTrue(server.offlineBills?.recent.isEmpty == true)
        api.invalidate()
        XCTAssertTrue(bills.recent.isEmpty)
    }

    @MainActor func testMissingOriginalCannotTurnAnEditDraftIntoACreateAfterRestart() async throws {
        let first = try api()
        let editor = try await edit(first)
        XCTAssertTrue(editor.saveDraft(api: first))
        first.invalidate()
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "json" })
        let data = try Data(contentsOf: file)
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var items = try XCTUnwrap(saved["items"] as? [[String: Any]])
        XCTAssertNotNil(items[0].removeValue(forKey: "original"))
        saved["items"] = items
        let damaged = try JSONSerialization.data(withJSONObject: saved)
        try damaged.write(to: file)
        let restored = try api()
        defer { restored.invalidate() }
        let bills = try XCTUnwrap(restored.offlineBills)
        XCTAssertTrue(bills.storageUnavailable)
        CoreMockURLProtocol.setHandler { _ in XCTFail("原单缺失时不可提交"); throw URLError(.badURL) }
        await bills.resume(api: restored)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertTrue(bills.items.isEmpty)
    }

    @MainActor func testCancelBeforeSendingAndSignOutOnUnauthorizedPatch() async throws {
        let first = try api()
        let editor = try await edit(first)
        let bills = try XCTUnwrap(first.offlineBills)
        let options = try await bills.options(api: first).values
        let row = try bills.store(editor.draft, replacing: nil, options: options, confirmed: true,
                                  api: first, original: Self.bill())
        try bills.remove(row.id, api: first)
        await bills.resume(api: first)
        XCTAssertTrue(bills.items.isEmpty)
        XCTAssertEqual(first.ledgerRevision, 0)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            return try Self.respond(request, "{}", status: 401)
        }
        _ = await editor.save(api: first)
        XCTAssertNil(first.offlineBills)
        XCTAssertTrue(bills.items.isEmpty)
        XCTAssertTrue(bills.recent.isEmpty)
        let other = try api(user: "other")
        let same = try api()
        defer { other.invalidate(); same.invalidate() }
        XCTAssertTrue(other.offlineBills?.items.isEmpty == true)
        let uncertain = try XCTUnwrap(same.offlineBills?.items.first)
        XCTAssertEqual(uncertain.original?.id, "bill")
        XCTAssertEqual(uncertain.status, .uncertain)
    }

    @MainActor func testFreshOnlineEditKeepsLegacyPurposeGuardWhenEditCapabilityIsMissing() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = LedgerTransactionEditorStore(transaction: try Self.bill())
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/offline/bill-options":
                return try Self.respond(request)
            case "/api/v1/categories", "/api/v1/accounts":
                let choices = try JSONDecoder().decode(JSONValue.self, from: Data(Self.choices.utf8))
                let key = try XCTUnwrap(request.url?.lastPathComponent)
                var entries = choices[key]
                if key == "accounts" {
                    var account = try XCTUnwrap(entries.arrayValue?.first?.objectValue)
                    account["initialBalanceCents"] = .integer(0)
                    entries = .array([.object(account)])
                }
                return try Self.respond(request, Self.json(.object(["items": entries])))
            case "/api/v1/financial-planning/bill-purposes/bill":
                return try Self.respond(request, """
                {"billPurpose":{"transactionId":"bill","transactionToken":"mock-token",
                "fundPurposeRevision":4,"fundPurpose":"joy"}}
                """)
            case "/api/v1/transactions/bill":
                var fields = try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: Data(Self.detail.utf8)).objectValue)
                fields.removeValue(forKey: "offlineEdit")
                fields["fundPurposeRevision"] = .integer(4)
                if request.httpMethod == "PATCH" {
                    writes += 1
                    let body = try Self.body(request)
                    XCTAssertEqual(body["expectedTransactionToken"], .string("mock-token"))
                    XCTAssertEqual(body["expectedFundPurposeRevision"], .integer(4))
                    XCTAssertNil(body.objectValue?["expectedEditRevision"])
                    fields["note"] = body["note"]
                }
                return try Self.respond(request, Self.json(.object(fields)))
            default:
                XCTFail("旧服务端只可使用原在线修改接口")
                throw URLError(.badURL)
            }
        }
        await editor.load(api: api)
        XCTAssertTrue(editor.ready, editor.error ?? "")
        XCTAssertFalse(editor.canSaveDraft)
        editor.draft.note = "在线修改"
        let success = await editor.save(api: api)
        XCTAssertTrue(success)
        XCTAssertEqual(writes, 1)
        XCTAssertTrue(api.offlineBills?.items.isEmpty == true)
        XCTAssertEqual(api.ledgerRevision, 1)
    }
}
