import Foundation
import XCTest
@testable import Jizhang

final class LedgerOfflineTransferTests: LedgerBillTestCase {
    static let accounts = """
    {"userId":"fixture","operationVersion":1,"transferOperationVersion":1,"categories":[],
     "accounts":[{"id":"cash","name":"现金","type":0,"isBuiltin":true,"updatedAt":42},
                 {"id":"bank","name":"备用账户","type":1,"isBuiltin":false,"updatedAt":83}]}
    """

    static func result(_ request: JSONValue, receipt: Bool = false) throws -> String {
        var row = try XCTUnwrap(request.objectValue)
        row["id"] = .string("fixture-transfer")
        row["updatedAt"] = .integer(100)
        let value: JSONValue = receipt ? .object([
            "operationId": request["operationId"], "method": .string("POST"),
            "resource": .string("/api/v1/offline/transfers"), "statusCode": .integer(201), "response": .object(row)
        ]) : .object(row)
        return String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    @MainActor private func prepare(_ api: APIClient) async -> LedgerTransferEditorStore {
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.url?.path, "/api/v1/offline/bill-options")
            return try Self.respond($0, Self.accounts)
        }
        let editor = LedgerTransferEditorStore()
        await editor.load(api: api)
        XCTAssertTrue(editor.canSaveDraft, editor.error ?? "")
        editor.draft.amount = "10"
        editor.draft.note = "备用金"
        editor.draft.date = Date(timeIntervalSince1970: 1_797_307_200.123)
        return editor
    }

    private func disconnect() {
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.httpMethod, "GET")
            throw URLError(.notConnectedToInternet)
        }
    }

    @MainActor private func queue(_ api: APIClient) async throws -> LedgerTransferWrite {
        let editor = await prepare(api)
        let mutation = try XCTUnwrap(api.offlineBills?.transfers)
        disconnect()
        let posted = await editor.save(api: api, mutation: mutation)
        XCTAssertFalse(posted)
        XCTAssertTrue(editor.recordedLocally)
        XCTAssertTrue(mutation.locked)
        let pending = try XCTUnwrap(mutation.pending)
        XCTAssertTrue(pending.queued)
        XCTAssertEqual(api.ledgerRevision, 0)
        return pending
    }

    @MainActor func testHomeShowsQueuedTransferOnlyInItsOwnSession() async throws {
        let first = try api()
        let bills = try XCTUnwrap(first.offlineBills)
        _ = try await queue(first)
        XCTAssertEqual(bills.homePending(api: first).transfers, "待同步 1 笔")
        XCTAssertNil(bills.homePending(api: first).bills)
        first.invalidate()
        XCTAssertNil(bills.homePending(api: first).transfers)
        let restored = try api()
        defer { restored.invalidate() }
        XCTAssertEqual(restored.offlineBills?.homePending(api: restored).transfers, "待同步 1 笔")
        XCTAssertEqual(restored.ledgerRevision, 0)
    }

    @MainActor func testIncompleteDraftSurvivesColdStartAndReconnectNeverConfirmsIt() async throws {
        let first = try api()
        let editor = await prepare(first)
        editor.draft.amount = "10."
        XCTAssertTrue(editor.saveDraft(api: first))
        let row = try XCTUnwrap(first.offlineBills?.transfers.entries.first)
        XCTAssertEqual(row.status, .draft)
        XCTAssertNil(first.offlineBills?.transfers.pending)
        XCTAssertEqual(first.ledgerRevision, 0)
        first.invalidate()

        let next = try api()
        defer { next.invalidate() }
        let bills = try XCTUnwrap(next.offlineBills)
        disconnect()
        let restored = LedgerTransferEditorStore(localID: row.id)
        await restored.load(api: next)
        XCTAssertTrue(restored.usingCachedOptions)
        XCTAssertEqual(restored.draft, editor.draft)
        let invalid = await restored.save(api: next, mutation: bills.transfers)
        XCTAssertFalse(invalid)
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.httpMethod, "GET")
            return try Self.respond($0, Self.accounts)
        }
        await bills.resume(api: next)
        XCTAssertEqual(bills.transfers.entries, [row])
        XCTAssertNil(bills.transfers.pending)
        XCTAssertEqual(next.ledgerRevision, 0)
    }

    @MainActor func testOfflineConfirmationReplacesDraftAndRestartsWithExactlyOneFrozenPost() async throws {
        let first = try api()
        let editor = await prepare(first)
        XCTAssertTrue(editor.saveDraft(api: first))
        let current = try XCTUnwrap(first.offlineBills?.transfers)
        let row = try XCTUnwrap(current.entries.first)
        disconnect()
        let reopened = LedgerTransferEditorStore(localID: row.id)
        await reopened.load(api: first)
        XCTAssertTrue(reopened.usingCachedOptions)
        let immediate = await reopened.save(api: first, mutation: current)
        XCTAssertFalse(immediate)
        XCTAssertTrue(current.entries.isEmpty)
        let write = try XCTUnwrap(current.pending)
        XCTAssertTrue(write.queued)
        XCTAssertNotEqual(write.id, row.id)
        XCTAssertEqual(write.body["expectedUserId"], .string("fixture"))
        XCTAssertEqual(write.body["expectedFromAccountUpdatedAt"], .integer(42))
        XCTAssertEqual(write.body["expectedToAccountUpdatedAt"], .integer(83))
        XCTAssertEqual(write.body["date"], .integer(1_797_307_200_123))
        XCTAssertEqual(write.body["amountCents"], .integer(1000))
        XCTAssertEqual(first.ledgerRevision, 0)
        first.invalidate()

        let next = try api()
        defer { next.invalidate() }
        let bills = try XCTUnwrap(next.offlineBills)
        XCTAssertEqual(bills.transfers.pending, write)
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" {
                return try Self.respond(request, Self.accounts.replacingOccurrences(of: "83", with: "84"))
            }
            writes += 1
            XCTAssertEqual(request.url?.path, "/api/v1/offline/transfers")
            XCTAssertEqual(try Self.body(request), write.body)
            return try Self.respond(request, Self.result(write.body), status: 201)
        }
        async let left: Void = bills.resume(api: next)
        async let right: Void = bills.resume(api: next)
        _ = await (left, right)
        await bills.resume(api: next)
        XCTAssertEqual(writes, 1)
        XCTAssertNil(bills.transfers.pending)
        XCTAssertEqual(bills.transfers.entries.map(\.status), [.posted])
        XCTAssertEqual(bills.transfers.outstanding, 0)
        XCTAssertEqual(next.ledgerRevision, 1)
    }

    @MainActor func testOnlyUnsentCanCancelAndOldServersCannotReceiveTheQueue() async throws {
        let api = try api()
        defer { api.invalidate() }
        let write = try await queue(api)
        let bills = try XCTUnwrap(api.offlineBills)
        let mutation = bills.transfers
        mutation.acknowledgeManualCheck(api: api)
        for status in [200, 404] {
            CoreMockURLProtocol.setHandler {
                XCTAssertEqual($0.url?.path, "/api/v1/offline/bill-options")
                XCTAssertEqual($0.httpMethod, "GET")
                return try Self.respond($0, Self.choices, status: status)
            }
            await bills.resume(api: api)
            let sent = await mutation.reconcile(api: api)
            XCTAssertFalse(sent)
            XCTAssertEqual(mutation.pending, write)
        }
        try mutation.removeLocal(write.id, api: api)
        XCTAssertNil(mutation.pending)
        XCTAssertFalse(mutation.locked)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testTimeoutPersistsBeforeSendingAndReopensWithLookupOnly() async throws {
        let first = try api()
        let frozen = try await queue(first)
        let bills = try XCTUnwrap(first.offlineBills)
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                posts += 1
                XCTAssertEqual(try Self.body(request), frozen.body)
                throw URLError(.timedOut)
            }
            if request.url?.path.contains("/operations/") == true { throw URLError(.networkConnectionLost) }
            return try Self.respond(request, Self.accounts)
        }
        await bills.resume(api: first)
        XCTAssertEqual(bills.transfers.pending?.queued, false)
        XCTAssertThrowsError(try bills.transfers.removeLocal(frozen.id, api: first))
        XCTAssertEqual(first.ledgerRevision, 0)
        first.invalidate()
        XCTAssertNil(bills.transfers.pending)
        let next = try api()
        defer { next.invalidate() }
        let restored = try XCTUnwrap(next.offlineBills)
        XCTAssertEqual(restored.transfers.pending?.body, frozen.body)
        var reads = 0
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path.contains("/operations/") == true {
                reads += 1
                XCTAssertEqual(request.url?.lastPathComponent, frozen.operationId)
                return try Self.respond(request, Self.result(frozen.body, receipt: true))
            }
            return try Self.respond(request, Self.accounts)
        }
        await restored.resume(api: next)
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(reads, 1)
        XCTAssertNil(restored.transfers.pending)
        XCTAssertEqual(restored.transfers.entries.first?.status, .posted)
        XCTAssertEqual(next.ledgerRevision, 1)
    }

    @MainActor func testMissingReceiptRechecksCapabilityAndOriginalBodyOnlyOnExplicitRetry() async throws {
        let api = try api()
        defer { api.invalidate() }
        let frozen = try await queue(api)
        let bills = try XCTUnwrap(api.offlineBills)
        let mutation = bills.transfers
        var posts = [JSONValue]()
        var reads = 0
        var upgraded = true
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                posts.append(try Self.body(request))
                if posts.count == 1 { throw URLError(.timedOut) }
                return try Self.respond(request, Self.result(frozen.body), status: 201)
            }
            if request.url?.path.contains("/operations/") == true {
                reads += 1
                return try Self.respond(request, "{}", status: 404)
            }
            return try Self.respond(request, upgraded ? Self.accounts : Self.choices)
        }
        await bills.resume(api: api)
        XCTAssertTrue(mutation.canRetry)
        upgraded = false
        let downgraded = await mutation.reconcile(api: api, retry: true)
        XCTAssertFalse(downgraded)
        XCTAssertFalse(mutation.canRetry)
        upgraded = true
        await bills.resume(api: api)
        XCTAssertEqual(posts, [frozen.body])
        XCTAssertEqual(reads, 3)
        let retried = await mutation.reconcile(api: api, retry: true)
        XCTAssertTrue(retried)
        XCTAssertEqual(reads, 4)
        XCTAssertEqual(posts, [frozen.body, frozen.body])
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testWrongResourceOrFieldsNeverUnlockAnUncertainTransfer() async throws {
        let api = try api()
        defer { api.invalidate() }
        let write = try await queue(api)
        let bills = try XCTUnwrap(api.offlineBills)
        let receipt = try Self.result(write.body, receipt: true)
        var responses = [receipt.replacingOccurrences(of: "offline", with: "other"),
                         receipt.replacingOccurrences(of: "1000", with: "999")]
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                posts += 1
                return try Self.respond(request, #"{"error":{"code":"FINANCIAL_OPERATION_MISMATCH"}}"#, status: 409)
            }
            if request.url?.path.contains("/operations/") == true {
                return try Self.respond(request, responses.removeFirst())
            }
            return try Self.respond(request, Self.accounts)
        }
        await bills.resume(api: api)
        await bills.resume(api: api)
        XCTAssertEqual(posts, 1)
        XCTAssertFalse(bills.transfers.canRetry)
        XCTAssertEqual(bills.transfers.pending?.body, write.body)
        XCTAssertFalse(bills.transfers.pending?.queued ?? true)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testConflictRequiresReselectionWithoutReplacingTheOtherAccountOrLosingNote() async throws {
        let api = try api()
        defer { api.invalidate() }
        let write = try await queue(api)
        let bills = try XCTUnwrap(api.offlineBills)
        let mutation = bills.transfers
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                posts += 1
                return try Self.respond(request, #"{"error":{"code":"FINANCIAL_REVISION_CONFLICT"}}"#, status: 409)
            }
            return try Self.respond(request, Self.accounts.replacingOccurrences(of: "83", with: "85"))
        }
        await bills.resume(api: api)
        await bills.resume(api: api)
        XCTAssertEqual(posts, 1)
        XCTAssertFalse(mutation.locked)
        let failed = try XCTUnwrap(mutation.entries.first)
        XCTAssertEqual(failed.status, .failed)
        let editor = LedgerTransferEditorStore(localID: failed.id)
        await editor.load(api: api)
        XCTAssertEqual(editor.draft.fromAccountId, "cash")
        XCTAssertEqual(editor.draft.toAccountId, "")
        XCTAssertEqual(editor.draft.note, write.fields.note)
        let missing = await editor.save(api: api, mutation: mutation)
        XCTAssertFalse(missing)
        editor.draft.toAccountId = "bank"
        disconnect()
        _ = await editor.save(api: api, mutation: mutation)
        let next = try XCTUnwrap(mutation.pending)
        XCTAssertNotEqual(next.id, write.id)
        XCTAssertEqual(next.body["expectedToAccountUpdatedAt"], .integer(85))
        XCTAssertTrue(mutation.entries.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testStaleSheetsCannotOverwriteDraftAndDisabledAccountsDoNotGetReplaced() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = await prepare(api)
        XCTAssertTrue(editor.saveDraft(api: api))
        let mutation = try XCTUnwrap(api.offlineBills?.transfers)
        let id = try XCTUnwrap(mutation.entries.first?.id)
        CoreMockURLProtocol.setHandler {
            XCTAssertEqual($0.httpMethod, "GET")
            return try Self.respond($0, Self.accounts.replacingOccurrences(of: "cash", with: "new"))
        }
        let left = LedgerTransferEditorStore(localID: id)
        let right = LedgerTransferEditorStore(localID: id)
        await left.load(api: api)
        await right.load(api: api)
        XCTAssertEqual(left.draft.fromAccountId, "")
        left.draft.fromAccountId = "new"
        right.draft.fromAccountId = "new"
        left.draft.note = "修改"
        XCTAssertTrue(left.saveDraft(api: api))
        let stale = await right.save(api: api, mutation: mutation)
        XCTAssertFalse(stale)
        XCTAssertEqual(mutation.entries.map(\.draft.note), ["修改"])
        XCTAssertNil(mutation.pending)
    }

    @MainActor func test401ClearsMemoryAndOtherUsersOrServersCannotSendTheRequest() async throws {
        let first = try api()
        let write = try await queue(first)
        let bills = try XCTUnwrap(first.offlineBills)
        let other = try api(user: "other")
        let server = try api(port: ":9443")
        defer { other.invalidate(); server.invalidate() }
        for foreign in [other, server] {
            XCTAssertNil(foreign.offlineBills?.transfers.pending)
            XCTAssertThrowsError(try bills.transfers.removeLocal(write.id, api: foreign))
            let sent = await bills.transfers.reconcile(api: foreign)
            XCTAssertFalse(sent)
        }
        CoreMockURLProtocol.setHandler {
            if $0.httpMethod == "POST" { return try Self.respond($0, "{}", status: 401) }
            return try Self.respond($0, Self.accounts)
        }
        await bills.resume(api: first)
        XCTAssertNil(first.offlineBills)
        XCTAssertNil(bills.transfers.pending)
        XCTAssertEqual(first.ledgerRevision, 0)
        let next = try api()
        defer { next.invalidate() }
        XCTAssertEqual(next.offlineBills?.transfers.pending?.queued, false)
        XCTAssertEqual(next.offlineBills?.transfers.pending?.body, write.body)
    }

    @MainActor func testNoCacheOrMismatchedActorCannotCreateAnOfflineRequest() async throws {
        let api = try api()
        defer { api.invalidate() }
        let editor = LedgerTransferEditorStore()
        disconnect()
        await editor.load(api: api)
        XCTAssertFalse(editor.ready)
        XCTAssertEqual(editor.error, LedgerTransferEditError.noCache.localizedDescription)
        CoreMockURLProtocol.setHandler {
            try Self.respond($0, Self.accounts.replacingOccurrences(of: "fixture", with: "other"))
        }
        await editor.load(api: api)
        XCTAssertFalse(editor.canSaveDraft)
        XCTAssertFalse(editor.ready)
        XCTAssertNil(api.offlineBills?.transfers.pending)
    }

    @MainActor func testServerWithoutOfflineTransferSupportCanOnlyReceiveFreshOnlineCreates() async throws {
        let api = try api()
        defer { api.invalidate() }
        let original = await prepare(api)
        let mutation = try XCTUnwrap(api.offlineBills?.transfers)
        XCTAssertTrue(original.saveDraft(api: api))
        let draft = try XCTUnwrap(mutation.entries.first)
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/offline/bill-options":
                return try Self.respond(request, Self.choices)
            case "/api/v1/accounts":
                let accounts = """
                {"items":[{"id":"cash","name":"现金","type":0,"isBuiltin":true,"initialBalanceCents":0},
                          {"id":"bank","name":"备用账户","type":1,"isBuiltin":false,"initialBalanceCents":0}]}
                """
                return try Self.respond(request, accounts)
            case "/api/v1/transfers/capabilities":
                return try Self.respond(request, #"{"userId":"fixture","operationVersion":1}"#)
            case "/api/v1/transfers":
                writes += 1
                let body = try Self.body(request)
                XCTAssertEqual(body["expectedUserId"], .null)
                return try Self.respond(request, Self.result(body), status: 201)
            default:
                XCTFail("旧服务端不能收到离线转账")
                throw URLError(.badURL)
            }
        }
        let local = LedgerTransferEditorStore(localID: draft.id)
        await local.load(api: api)
        XCTAssertFalse(local.ready)
        let rejected = await local.save(api: api, mutation: mutation)
        XCTAssertFalse(rejected)
        XCTAssertEqual(writes, 0)
        let fresh = LedgerTransferEditorStore()
        await fresh.load(api: api)
        XCTAssertTrue(fresh.ready)
        XCTAssertFalse(fresh.canSaveDraft)
        fresh.draft.amount = "2"
        let posted = await fresh.save(api: api, mutation: mutation)
        XCTAssertTrue(posted)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(mutation.entries, [draft])
        XCTAssertNil(mutation.pending)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testCorruptOrForeignJournalCannotAutoSendOrOverwriteConfirmedTransfer() async throws {
        let first = try api()
        let write = try await queue(first)
        first.invalidate()
        let folder = directory.appendingPathComponent("Transfers")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let saved = try Data(contentsOf: file)
        let original = try JSONDecoder().decode(LedgerTransferJournal.self, from: saved)
        let foreign = LedgerTransferJournal(scope: "other", pending: write)
        var wrongActor = original
        wrongActor.pending?.offline = LedgerTransferReferences(userID: "other", fromVersion: 42, toVersion: 83, queued: true)
        for invalid in [Data("corrupt".utf8), try JSONEncoder().encode(foreign), try JSONEncoder().encode(wrongActor)] {
            try invalid.write(to: file)
            let next = try api()
            let bills = try XCTUnwrap(next.offlineBills)
            CoreMockURLProtocol.setHandler {
                XCTAssertEqual($0.httpMethod, "GET")
                return try Self.respond($0, Self.accounts)
            }
            await bills.resume(api: next)
            XCTAssertTrue(bills.transfers.storageUnavailable)
            XCTAssertTrue(bills.transfers.locked)
            XCTAssertNil(bills.transfers.pending)
            XCTAssertEqual(try Data(contentsOf: file), invalid)
            next.invalidate()
        }
        try saved.write(to: file)
        let restored = try api()
        defer { restored.invalidate() }
        XCTAssertEqual(restored.offlineBills?.transfers.pending, write)
    }

    @MainActor func testSameTransferTwiceHasSeparateIDsAndHistoryRetainsOnlyTwentySuccesses() async throws {
        let api = try api()
        defer { api.invalidate() }
        let mutation = try XCTUnwrap(api.offlineBills?.transfers)
        let original = await prepare(api)
        XCTAssertTrue(original.saveDraft(api: api))
        var ids = Set<String>()
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                let body = try Self.body(request)
                ids.insert(try XCTUnwrap(body["operationId"].stringValue))
                return try Self.respond(request, Self.result(body), status: 201)
            }
            return try Self.respond(request, Self.accounts)
        }
        for _ in 0..<21 {
            let editor = LedgerTransferEditorStore()
            await editor.load(api: api)
            editor.draft = original.draft
            let saved = await editor.save(api: api, mutation: mutation)
            XCTAssertTrue(saved)
            let doubleTap = await editor.save(api: api, mutation: mutation)
            XCTAssertFalse(doubleTap)
        }
        XCTAssertEqual(ids.count, 21)
        XCTAssertEqual(api.ledgerRevision, 21)
        XCTAssertEqual(mutation.entries.filter { $0.status == .posted }.count, 20)
        XCTAssertEqual(mutation.entries.last?.status, .draft)
        XCTAssertEqual(mutation.outstanding, 1)
    }
}
