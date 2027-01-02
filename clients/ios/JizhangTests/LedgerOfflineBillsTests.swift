import Foundation
import XCTest
@testable import Jizhang

class LedgerBillTestCase: XCTestCase {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static let choices = """
    {"userId":"fixture","operationVersion":1,
     "accounts":[{"id":"cash","name":"现金","type":0,"isBuiltin":true,"updatedAt":42}],
     "categories":[
       {"id":"food","type":0,"name":"餐饮","icon":"food","color":12,"isBuiltin":true,"updatedAt":17},
       {"id":"builtin-income-other","type":1,"name":"其他收入","icon":"other","color":0,"isBuiltin":true,"updatedAt":19},
       {"id":"builtin-income-salary","type":1,"name":"工资","icon":"other","color":0,"isBuiltin":true,"updatedAt":20},
       {"id":"builtin-income-refund","type":1,"name":"退款","icon":"other","color":0,"isBuiltin":true,"updatedAt":21}]}
    """

    override func tearDownWithError() throws {
        CoreMockURLProtocol.setHandler(nil)
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    @MainActor func api(user: String? = "fixture", port: String = "") throws -> APIClient {
        let address = try ServerAddress.parse("https://example.com" + port)
        let credentials = CoreMemoryCredentialStore()
        try credentials.save(SessionCookie(value: "fixture-token", domain: "example.com", path: "/",
            secure: true, hostOnly: true, expiresAt: Date().addingTimeInterval(3600)), server: address.absoluteString)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: address, credentialStore: credentials, configuration: config)
        api.activateOfflineBills(userID: user, directory: directory)
        return api
    }

    static func respond(_ request: URLRequest, _ json: String = choices, status: Int = 200) throws -> (HTTPURLResponse, Data) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                     headerFields: ["Content-Type": "application/json"]))
        return (response, Data(json.utf8))
    }

    static func body(_ request: URLRequest) throws -> JSONValue {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { throw URLError(.cannotDecodeContentData) }
                if count == 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    static func saved(_ body: JSONValue, receipt: Bool = false) throws -> String {
        var fields = try XCTUnwrap(body.objectValue)
        fields["id"] = .string("example-bill")
        fields["updatedAt"] = .integer(3)
        let value: JSONValue = receipt ? .object([
            "operationId": body["operationId"], "resource": .string("/api/v1/offline/transactions"),
            "method": .string("POST"), "statusCode": .integer(201), "response": .object(fields)
        ]) : .object(fields)
        return String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    @MainActor func editor(_ api: APIClient) async -> LedgerTransactionEditorStore {
        CoreMockURLProtocol.setHandler { try Self.respond($0) }
        let editor = LedgerTransactionEditorStore()
        await editor.load(api: api)
        XCTAssertTrue(editor.ready, editor.error ?? "")
        editor.draft.amount = "12.34+1"
        editor.draft.note = "示例"
        editor.draft.tags = "早餐，早餐"
        editor.draft.date = Date(timeIntervalSince1970: 1797307200.123)
        editor.draft.purpose = .joy
        return editor
    }
}

final class LedgerPendingSummaryTests: XCTestCase {
    func testOnlyUnfinishedOperationsContributeAndReviewComesFirst() {
        XCTAssertNil(LedgerPendingSummary(bills: [.posted]).detail)
        XCTAssertNil(LedgerPendingSummary(transfers: [.posted], pendingQueued: nil).detail)
        let bills = LedgerPendingSummary(bills: [.draft, .queued, .failed, .uncertain, .posted, .draft])
        XCTAssertEqual(bills.detail, "需核对 2 笔 · 待同步 1 笔 · 本机草稿 2 笔")
        let queue = LedgerPendingSummary(transfers: [.draft, .failed, .posted], pendingQueued: true)
        XCTAssertEqual(queue.detail, "需核对 1 笔 · 待同步 1 笔 · 本机草稿 1 笔")
        XCTAssertEqual(LedgerPendingSummary(transfers: [], pendingQueued: false).detail, "需核对 1 笔")
    }
}

final class LedgerOfflineBillsTests: LedgerBillTestCase {
    @MainActor func testHomePendingFollowsJournalWithoutAWriteOrARevisionChange() async throws {
        let first = try api()
        let journal = try XCTUnwrap(first.offlineBills)
        XCTAssertNil(journal.homePending(api: first).bills)
        let draft = await editor(first)
        XCTAssertTrue(draft.saveDraft(api: first))
        XCTAssertEqual(journal.homePending(api: first).bills, "本机草稿 1 笔")
        XCTAssertNil(journal.homePending(api: first).transfers)
        XCTAssertEqual(first.ledgerRevision, 0)
        let other = try api(user: "other")
        defer { other.invalidate() }
        XCTAssertNil(journal.homePending(api: other).bills)
        XCTAssertNil(other.offlineBills?.homePending(api: other).bills)
        first.invalidate()
        XCTAssertNil(journal.homePending(api: first).bills)
        let reopened = try api()
        defer { reopened.invalidate() }
        let restored = try XCTUnwrap(reopened.offlineBills)
        XCTAssertEqual(restored.homePending(api: reopened).bills, "本机草稿 1 笔")
        try restored.remove(XCTUnwrap(restored.items.first).id, api: reopened)
        XCTAssertNil(restored.homePending(api: reopened).bills)
        XCTAssertEqual(reopened.ledgerRevision, 0)
    }

    @MainActor func testDraftSurvivesOfflineRestartButReconnectDoesNotConfirmIt() async throws {
        let api = try api()
        let editor = await editor(api)
        editor.draft.amount = "12+"
        XCTAssertTrue(editor.saveDraft(api: api))
        let saved = try XCTUnwrap(api.offlineBills?.items.first)
        XCTAssertEqual(saved.status, .draft)
        XCTAssertNil(saved.request)
        XCTAssertEqual(api.ledgerRevision, 0)
        api.invalidate()

        let reopened = try self.api()
        defer { reopened.invalidate() }
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let restored = LedgerTransactionEditorStore(localID: saved.id)
        await restored.load(api: reopened)
        XCTAssertTrue(restored.ready)
        XCTAssertTrue(restored.usingCachedOptions)
        XCTAssertEqual(restored.draft, editor.draft)
        XCTAssertEqual(restored.availableModes, [.expense, .income])
        XCTAssertEqual(restored.metadata.categories.map(\.id), ["food", "builtin-income-other"])
        restored.selectMode(.refund)
        XCTAssertFalse(restored.draft.isRefund)
        let bills = try XCTUnwrap(reopened.offlineBills)
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.httpMethod, "GET")
            return try Self.respond($0)
        }
        await bills.resume(api: reopened)
        XCTAssertEqual(bills.items.first?.status, .draft)
        XCTAssertEqual(reopened.ledgerRevision, 0)
    }

    @MainActor func testConfirmedIncomeIsQueuedAcrossRestartsAndSentOnceWithoutChangingServerTotalsEarly() async throws {
        let api = try api()
        _ = await editor(api)
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let offline = LedgerTransactionEditorStore(initialType: .income)
        await offline.load(api: api)
        offline.draft.amount = "0.01"
        let immediate = await offline.save(api: api)
        XCTAssertFalse(immediate)
        XCTAssertEqual(offline.localOutcome, .queued)
        let pending = try XCTUnwrap(api.offlineBills?.items.first)
        XCTAssertEqual(pending.status, .queued)
        XCTAssertEqual(api.ledgerRevision, 0)
        api.invalidate()

        let reopened = try self.api()
        defer { reopened.invalidate() }
        let bills = try XCTUnwrap(reopened.offlineBills)
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            guard request.httpMethod == "POST" else { return try Self.respond(request) }
            writes += 1
            XCTAssertEqual(request.url?.path, "/api/v1/offline/transactions")
            let body = try Self.body(request)
            XCTAssertEqual(body, pending.request)
            XCTAssertEqual(body["expectedUserId"], .string("fixture"))
            XCTAssertEqual(body["expectedCategoryUpdatedAt"], .integer(19))
            XCTAssertEqual(body["expectedAccountUpdatedAt"], .integer(42))
            XCTAssertEqual(body["amountCents"], .integer(1))
            return try Self.respond(request, Self.saved(body), status: 201)
        }
        async let first: Void = bills.resume(api: reopened)
        async let second: Void = bills.resume(api: reopened)
        _ = await (first, second)
        await bills.resume(api: reopened)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(bills.items.first?.status, .posted)
        XCTAssertEqual(bills.items.first?.transactionId, "example-bill")
        XCTAssertEqual(reopened.ledgerRevision, 1)
        XCTAssertEqual(bills.outstanding, 0)
    }

    @MainActor func testLostPostResponseIsReadBackAfterRestartWithoutASecondWrite() async throws {
        let api = try api()
        let editor = await editor(api)
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            writes += 1
            let body = try Self.body(request)
            XCTAssertEqual(body["amountCents"], .integer(1334))
            XCTAssertEqual(body["date"], .integer(1797307200123))
            XCTAssertEqual(body["tags"], .array([.string("早餐")]))
            XCTAssertEqual(body["fundPurpose"], .string("joy"))
            throw URLError(.timedOut)
        }
        let saved = await editor.save(api: api)
        XCTAssertFalse(saved)
        let row = try XCTUnwrap(api.offlineBills?.items.first)
        XCTAssertEqual(row.status, .uncertain)
        XCTAssertThrowsError(try api.offlineBills?.remove(row.id, api: api))
        XCTAssertFalse(editor.saveDraft(api: api))
        let second = await editor.save(api: api)
        XCTAssertFalse(second)
        api.invalidate()

        let next = try self.api()
        defer { next.invalidate() }
        let bills = try XCTUnwrap(next.offlineBills)
        var lookups = 0
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path.contains("/operations/") == true {
                lookups += 1
                XCTAssertEqual(request.url?.lastPathComponent, row.id.uuidString.lowercased())
                return try Self.respond(request, Self.saved(XCTUnwrap(row.request), receipt: true))
            }
            return try Self.respond(request)
        }
        await bills.resume(api: next)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(bills.items.first?.status, .posted)
        XCTAssertEqual(next.ledgerRevision, 1)
    }

    @MainActor func testMissingReceiptRequiresExplicitRetryOfFrozenRequestAndChecksAgain() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        var writes = [JSONValue]()
        var lookups = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                let body = try Self.body(request)
                writes.append(body)
                if writes.count == 1 { throw URLError(.networkConnectionLost) }
                return try Self.respond(request, Self.saved(body), status: 201)
            }
            if request.url?.path.contains("/operations/") == true {
                lookups += 1
                return try Self.respond(request, "{}", status: 404)
            }
            return try Self.respond(request)
        }
        _ = await editor.save(api: api)
        let bills = try XCTUnwrap(api.offlineBills)
        let id = try XCTUnwrap(bills.items.first?.id)
        await bills.resume(api: api)
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
        await bills.resume(api: api, retryID: id)
        XCTAssertEqual(lookups, 2)
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.first, writes.last)
        XCTAssertEqual(bills.items.first?.status, .posted)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testDefinitiveConflictPreservesDraftAndNeverSubstitutesMissingChoices() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        CoreMockURLProtocol.setHandler { request in
            try Self.respond(request, #"{"error":{"code":"FINANCIAL_REVISION_CONFLICT"}}"#, status: 409)
        }
        _ = await editor.save(api: api)
        let bills = try XCTUnwrap(api.offlineBills)
        let failed = try XCTUnwrap(bills.items.first)
        XCTAssertEqual(failed.status, .failed)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return try Self.respond(request, Self.choices.replacingOccurrences(of: "food", with: "other")
                .replacingOccurrences(of: "cash", with: "different"))
        }
        await bills.resume(api: api)
        let corrected = LedgerTransactionEditorStore(localID: failed.id)
        await corrected.load(api: api)
        XCTAssertEqual(corrected.draft.accountId, "")
        XCTAssertEqual(corrected.draft.categoryId, "")
        XCTAssertEqual(corrected.draft.note, editor.draft.note)
        let rejected = await corrected.save(api: api)
        XCTAssertFalse(rejected)
        XCTAssertEqual(bills.items.first?.id, failed.id)
        corrected.selectAccount("different")
        corrected.draft.categoryId = "other"
        XCTAssertTrue(corrected.saveDraft(api: api))
        XCTAssertEqual(bills.items.count, 1)
        XCTAssertEqual(bills.items.first?.status, .draft)
        XCTAssertNotEqual(bills.items.first?.id, failed.id)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testWrongReceiptAndWrongTransactionCannotUnlockAnUncertainBill() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        var sent: JSONValue?
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                XCTAssertNil(sent)
                let body = try Self.body(request)
                sent = body
                return try Self.respond(request, Self.saved(body).replacingOccurrences(of: "1334", with: "1000"), status: 201)
            }
            if request.url?.path.contains("/operations/") == true {
                let value = try Self.saved(XCTUnwrap(sent), receipt: true)
                return try Self.respond(request, value.replacingOccurrences(of: "POST", with: "PATCH"))
            }
            return try Self.respond(request)
        }
        _ = await editor.save(api: api)
        let bills = try XCTUnwrap(api.offlineBills)
        let row = try XCTUnwrap(bills.items.first)
        XCTAssertEqual(row.status, .uncertain)
        await bills.resume(api: api, retryID: row.id)
        XCTAssertEqual(bills.items.first?.status, .uncertain)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testUserAndServerIsolationAndInvalidationClearInMemoryAccess() async throws {
        let first = try api()
        let editor = await editor(first)
        let original = try XCTUnwrap(first.offlineBills)
        XCTAssertTrue(editor.saveDraft(api: first))
        let other = try api(user: "other")
        let server = try api(port: ":9443")
        let legacy = try api(user: nil)
        defer { other.invalidate(); server.invalidate(); legacy.invalidate() }
        XCTAssertNil(legacy.offlineBills)
        XCTAssertEqual(other.offlineBills?.items.count, 0)
        XCTAssertEqual(server.offlineBills?.items.count, 0)
        let id = try XCTUnwrap(original.items.first?.id)
        XCTAssertThrowsError(try original.remove(id, api: other))
        first.invalidate()
        XCTAssertTrue(original.items.isEmpty)
        XCTAssertNil(first.offlineBills)
        let restored = try api()
        defer { restored.invalidate() }
        XCTAssertEqual(restored.offlineBills?.items.first?.id, id)
        let wrong = LedgerTransactionEditorStore(localID: id)
        await wrong.load(api: other)
        XCTAssertFalse(wrong.ready)
        XCTAssertTrue(wrong.draft.note.isEmpty)
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let cold = LedgerTransactionEditorStore()
        await cold.load(api: other)
        XCTAssertFalse(cold.ready)
        XCTAssertEqual(cold.error, LedgerOfflineError.noCache.localizedDescription)
    }

    @MainActor func testCorruptStorageCannotBeOverwrittenOrSubmitted() async throws {
        let api = try api()
        let editor = await editor(api)
        XCTAssertTrue(editor.saveDraft(api: api))
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let data = try Data(contentsOf: file)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("fixture-token"))
        api.invalidate()
        let unreadable = Data("damaged".utf8)
        try unreadable.write(to: file)
        let reopened = try self.api()
        defer { reopened.invalidate() }
        CoreMockURLProtocol.setHandler { _ in XCTFail("本机记录不可读时不能发请求"); throw URLError(.badServerResponse) }
        let bills = try XCTUnwrap(reopened.offlineBills)
        XCTAssertTrue(bills.storageUnavailable)
        XCTAssertEqual(bills.homePending(api: reopened).bills, "本机记录暂时无法读取，需核对")
        await bills.resume(api: reopened)
        XCTAssertEqual(try Data(contentsOf: file), unreadable)
        try data.write(to: file)
        CoreMockURLProtocol.setHandler { try Self.respond($0) }
        await bills.resume(api: reopened)
        XCTAssertFalse(bills.storageUnavailable)
        XCTAssertEqual(bills.items.first?.status, .draft)
    }

    @MainActor func testOldServerCannotReceiveQueuedRequestsOrReplays() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        let bills = try XCTUnwrap(api.offlineBills)
        let options = try await bills.options(api: api).values
        let confirmed = try bills.store(editor.draft, replacing: nil, options: options, confirmed: true, api: api)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/offline/bill-options")
            return try Self.respond(request, "{}", status: 404)
        }
        await bills.resume(api: api)
        XCTAssertEqual(bills.notice, LedgerOfflineError.upgrade.localizedDescription)
        XCTAssertEqual(bills.items.first?.status, .queued)
        XCTAssertEqual(api.ledgerRevision, 0)
        try bills.remove(confirmed.id, api: api)
        XCTAssertTrue(bills.items.isEmpty)
    }

    @MainActor func testStaleEditorCannotConfirmAReplacedDraftAndSpecialFlowsAreExcluded() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        let bills = try XCTUnwrap(api.offlineBills)
        editor.selectMode(.income)
        editor.draft.categoryId = "builtin-income-salary"
        XCTAssertFalse(editor.canSaveDraft)
        editor.selectMode(.refund)
        XCTAssertFalse(editor.canSaveDraft)
        editor.selectMode(.expense)
        XCTAssertTrue(editor.saveDraft(api: api))
        let id = try XCTUnwrap(bills.items.first?.id)
        let left = LedgerTransactionEditorStore(localID: id)
        let right = LedgerTransactionEditorStore(localID: id)
        await left.load(api: api)
        await right.load(api: api)
        left.draft.note = "已修改"
        XCTAssertTrue(left.saveDraft(api: api))
        CoreMockURLProtocol.setHandler { _ in XCTFail("过期编辑器不能写账"); throw URLError(.badServerResponse) }
        let stale = await right.save(api: api)
        XCTAssertFalse(stale)
        XCTAssertEqual(bills.items.count, 1)
        XCTAssertEqual(bills.items.first?.draft.note, "已修改")
        XCTAssertEqual(bills.items.first?.status, .draft)
    }

    @MainActor func testContinuousEntryCreatesIndependentOperationsAfterConfirmedSuccess() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        var operations = Set<String>()
        CoreMockURLProtocol.setHandler { request in
            let body = try Self.body(request)
            operations.insert(try XCTUnwrap(body["operationId"].stringValue))
            XCTAssertEqual(body["isRefund"], .bool(false))
            return try Self.respond(request, Self.saved(body), status: 201)
        }
        for _ in 0..<2 {
            editor.draft.amount = "1"
            let saved = await editor.saveAndResetForNextEntry(api: api)
            XCTAssertTrue(saved)
            XCTAssertTrue(editor.draft.amount.isEmpty)
        }
        XCTAssertEqual(operations.count, 2)
        XCTAssertEqual(api.ledgerRevision, 2)
        XCTAssertEqual(api.offlineBills?.items.map(\.status), [.posted, .posted])
    }

    @MainActor func test401DuringPostClearsVisibleRecordsAndKeepsSameUserRecoveryReadOnly() async throws {
        let api = try api()
        let editor = await editor(api)
        let original = try XCTUnwrap(api.offlineBills)
        CoreMockURLProtocol.setHandler { try Self.respond($0, "{}", status: 401) }
        _ = await editor.save(api: api)
        XCTAssertNil(api.offlineBills)
        XCTAssertTrue(original.items.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
        let other = try self.api(user: "other")
        defer { other.invalidate() }
        XCTAssertTrue(other.offlineBills?.items.isEmpty == true)
        let same = try self.api()
        defer { same.invalidate() }
        let bills = try XCTUnwrap(same.offlineBills)
        XCTAssertEqual(bills.items.first?.status, .uncertain)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path.contains("/operations/") == true {
                return try Self.respond(request, "{}", status: 404)
            }
            return try Self.respond(request)
        }
        await bills.resume(api: same)
        XCTAssertEqual(bills.items.first?.status, .uncertain)
        XCTAssertEqual(same.ledgerRevision, 0)
    }

    @MainActor func testServerFailureCannotBeMistakenForDefinitiveValidationRejection() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await editor(api)
        CoreMockURLProtocol.setHandler { try Self.respond($0, #"{"error":{"code":"VALIDATION"}}"#, status: 500) }
        _ = await editor.save(api: api)
        XCTAssertEqual(api.offlineBills?.items.first?.status, .uncertain)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testWithdrawnServerFeatureKeepsFreshOnlineEditorAvailable() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = LedgerTransactionEditorStore()
        CoreMockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/offline/bill-options": return try Self.respond(request, "{}", status: 404)
            case "/api/v1/categories":
                return try Self.respond(request, #"{"items":[{"id":"food","name":"餐饮","type":0,"icon":"food","color":12,"isBuiltin":true}]}"#)
            case "/api/v1/accounts":
                return try Self.respond(request, #"{"items":[{"id":"cash","name":"现金","type":0,"isBuiltin":true,"initialBalanceCents":0}]}"#)
            case "/api/v1/transactions":
                return try Self.respond(request, Self.saved(Self.body(request)), status: 201)
            default: throw URLError(.badURL)
            }
        }
        await editor.load(api: api)
        XCTAssertTrue(editor.ready)
        XCTAssertFalse(editor.canSaveDraft)
        editor.draft.amount = "4"
        let saved = await editor.save(api: api)
        XCTAssertTrue(saved)
        XCTAssertTrue(api.offlineBills?.items.isEmpty == true)
        XCTAssertEqual(api.ledgerRevision, 1)
    }
}
