import Foundation
import XCTest
@testable import Jizhang

final class LedgerTransferEditingTests: XCTestCase {
    private func account(_ id: String, _ name: String) throws -> LedgerAccount {
        try JSONDecoder().decode(LedgerAccount.self, from: Data(
            "{\"id\":\"\(id)\",\"name\":\"\(name)\",\"type\":1,\"initialBalanceCents\":0,\"isBuiltin\":false}".utf8))
    }

    func testBodyCarriesBothAccountsIntegerCentsAndEpochDate() throws {
        let accounts = [try account("cash", "现金"), try account("bank", "储蓄卡")]
        var draft = LedgerTransferDraft()
        draft.fromAccountId = "bank"
        draft.toAccountId = "cash"
        draft.amount = "12.34"
        draft.note = "搬钱"
        draft.date = Date(timeIntervalSince1970: 1_700_000_000)

        let body = try draft.body(usableAccounts: accounts)
        XCTAssertEqual(body["fromAccountId"].stringValue, "bank")
        XCTAssertEqual(body["toAccountId"].stringValue, "cash")
        XCTAssertEqual(body["amountCents"].intValue, 1_234)
        XCTAssertEqual(body["date"].intValue, 1_700_000_000_000)
        XCTAssertEqual(body["note"].stringValue, "搬钱")
        // A transfer is neither income nor expense: the body carries no type, category or refund.
        let keys = Set(body.objectValue?.keys.map { $0 } ?? [])
        XCTAssertEqual(keys, ["fromAccountId", "toAccountId", "amountCents", "date", "note"])
        XCTAssertEqual(body["type"], .null)
        XCTAssertEqual(body["categoryId"], .null)
    }

    func testBodyRefusesTheSameAccountAndDisabledAccounts() throws {
        let accounts = [try account("cash", "现金"), try account("bank", "储蓄卡")]
        var draft = LedgerTransferDraft()
        draft.amount = "1"
        draft.fromAccountId = "bank"
        draft.toAccountId = "bank"
        XCTAssertThrowsError(try draft.body(usableAccounts: accounts))
        draft.toAccountId = "removed"
        XCTAssertThrowsError(try draft.body(usableAccounts: accounts)) { error in
            XCTAssertEqual(error as? LedgerTransferEditError, .reusedAccount)
        }
        draft.toAccountId = "cash"
        draft.fromAccountId = ""
        XCTAssertThrowsError(try draft.body(usableAccounts: accounts))
        // The new-transfer form starts with an empty amount: it must be rejected locally, never
        // reported as an unconfirmed submission.
        draft.fromAccountId = "bank"
        draft.amount = ""
        XCTAssertThrowsError(try draft.body(usableAccounts: accounts))
        draft.amount = "0"
        XCTAssertThrowsError(try draft.body(usableAccounts: accounts))
    }

    func testExistingTransferRoundTripsBackIntoTheDraft() throws {
        let transfer = try JSONDecoder().decode(LedgerTransfer.self, from: Data("""
            {"id":"t1","fromAccountId":"bank","toAccountId":"cash","amountCents":123456,
             "date":1700000000000,"note":"搬钱","updatedAt":0}
            """.utf8))
        let draft = LedgerTransferDraft(transfer: transfer)
        XCTAssertEqual(draft.amount, "1234.56")
        XCTAssertEqual(draft.fromAccountId, "bank")
        XCTAssertEqual(draft.toAccountId, "cash")
        XCTAssertEqual(draft.note, "搬钱")
        XCTAssertEqual(LedgerBillDates.milliseconds(draft.date), 1_700_000_000_000)
    }
}

final class LedgerTransferFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let row = LedgerTransfer(id: "t1", fromAccountId: "cash", toAccountId: "bank", amountCents: 1000,
                             date: 1_700_000_000_123, note: "测试转账", updatedAt: 1)
    var capabilityStatus = 200
    var receiptStatus = 404
    var writeStatus = 0
    var userID = "fixture-owner"
    var writes: [(method: String, path: String, body: JSONValue)] = []
    var lookups: [String] = []
    var overrideReceipt: [String: JSONValue] = [:]
    var overrideResponse: JSONValue?

    @MainActor func client(_ server: String = "https://example.com") throws -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        CoreMockURLProtocol.setHandler { [self] in try handle($0) }
        return try APIClient(baseURL: ServerAddress.parse(server), credentialStore: CoreMemoryCredentialStore(),
                             restoreSession: false, configuration: config)
    }

    @MainActor func mutation(_ api: APIClient, owner: String = "fixture-owner") -> LedgerTransferMutation {
        LedgerTransferMutation(api: api, userID: owner, directory: directory)
    }

    @MainActor func cleanup(_ clients: APIClient...) {
        CoreMockURLProtocol.setHandler(nil)
        clients.forEach { $0.invalidate() }
        if FileManager.default.fileExists(atPath: directory.path) {
            XCTAssertNoThrow(try FileManager.default.removeItem(at: directory))
        }
    }

    private func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try XCTUnwrap(request.url)
        let method = try XCTUnwrap(request.httpMethod)
        func response(_ status: Int, _ json: JSONValue) throws -> (HTTPURLResponse, Data) {
            if status == 0 { throw URLError(.timedOut) }
            let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                      headerFields: ["Content-Type": "application/json"]))
            return (http, status == 204 ? Data() : try JSONEncoder().encode(json))
        }
        if url.path == "/api/v1/accounts" {
            XCTAssertEqual(method, "GET")
            let accounts = ["cash", "bank"].map { id in
                JSONValue.object(["id": .string(id), "name": .string(id), "type": .integer(1),
                                  "initialBalanceCents": .integer(0), "isBuiltin": .bool(false)])
            }
            return try response(200, .object(["items": .array(accounts)]))
        }
        if url.path == "/api/v1/transfers/capabilities" {
            XCTAssertEqual(method, "GET")
            return try response(capabilityStatus, .object(["operationVersion": .integer(1), "userId": .string(userID)]))
        }
        var result = LedgerTransferFields(row).values
        result["id"] = .string(row.id)
        result["updatedAt"] = .integer(row.updatedAt)
        if url.path.hasPrefix("/api/v1/financial-planning/operations/") {
            XCTAssertEqual(method, "GET")
            let last = try XCTUnwrap(writes.last)
            let id = try XCTUnwrap(last.body["operationId"].stringValue)
            XCTAssertEqual(url.lastPathComponent, id)
            lookups.append(id)
            var record: [String: JSONValue] = [
                "operationId": .string(id), "resource": .string(last.path), "method": .string(last.method),
                "statusCode": .integer(last.method == "DELETE" ? 204 : last.method == "POST" ? 201 : 200),
                "response": last.method == "DELETE" ? .null : .object(result)
            ]
            record.merge(overrideReceipt) { _, updated in updated }
            return try response(receiptStatus, .object(record))
        }
        XCTAssertTrue(["POST", "PATCH", "DELETE"].contains(method))
        XCTAssertEqual(url.path, method == "POST" ? "/api/v1/transfers" : "/api/v1/transfers/t1")
        let payload = try body(request)
        let id = try XCTUnwrap(payload["operationId"].stringValue)
        XCTAssertEqual(UUID(uuidString: id)?.uuidString.lowercased(), id)
        writes.append((method, url.path, payload))
        return try response(writeStatus, overrideResponse ?? .object(result))
    }

    private func body(_ request: URLRequest) throws -> JSONValue {
        if let data = request.httpBody { return try JSONDecoder().decode(JSONValue.self, from: data) }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }
}

extension LedgerTransferEditingTests {
    @MainActor func testLostCreateResponseRecoveredByReadingReceiptOnly() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        let mutation = fixture.mutation(api)
        let editor = LedgerTransferEditorStore()
        await editor.load(api: api)
        let invalid = await editor.save(api: api, mutation: mutation)
        XCTAssertFalse(invalid)
        XCTAssertFalse(mutation.locked)
        XCTAssertTrue(fixture.writes.isEmpty)
        editor.draft = LedgerTransferDraft(transfer: fixture.row)
        fixture.receiptStatus = 200
        let saved = await editor.save(api: api, mutation: mutation)
        XCTAssertTrue(saved)
        let duplicate = await editor.save(api: api, mutation: mutation)
        XCTAssertFalse(duplicate)
        XCTAssertEqual(fixture.writes.map(\.method), ["POST"])
        XCTAssertEqual(fixture.lookups.count, 1)
        XCTAssertNil(mutation.pending)
        XCTAssertNil(fixture.mutation(api).pending)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testRetryFreezesEditAcrossRestartAndDoesNotCrossAccountsOrServers() async throws {
        let fixture = LedgerTransferFixture()
        let first = try fixture.client()
        let next = try fixture.client()
        let otherServer = try fixture.client("https://example.com:8443")
        defer { fixture.cleanup(first, next, otherServer) }
        let original = fixture.mutation(first)
        let editor = LedgerTransferEditorStore(transfer: fixture.row)
        await editor.load(api: first)
        let saved = await editor.save(api: first, mutation: original)
        XCTAssertFalse(saved)
        XCTAssertTrue(original.canRetry)
        let frozen = try XCTUnwrap(original.pending)
        XCTAssertEqual(frozen.action, .edit("t1"))
        editor.draft.amount = "999"
        let changed = await editor.save(api: first, mutation: original)
        XCTAssertFalse(changed)
        let foreign = await original.reconcile(api: next, retry: true)
        XCTAssertFalse(foreign)
        XCTAssertNil(fixture.mutation(next, owner: "fixture-other").pending)
        XCTAssertNil(fixture.mutation(otherServer).pending)
        XCTAssertEqual(fixture.lookups.count, 1)
        XCTAssertEqual(first.ledgerRevision, 0)
        first.invalidate()
        let restored = fixture.mutation(next)
        XCTAssertEqual(restored.pending, frozen)
        XCTAssertFalse(restored.canRetry)
        let premature = await restored.reconcile(api: next, retry: true)
        XCTAssertFalse(premature)
        let missing = await restored.reconcile(api: next)
        XCTAssertFalse(missing)
        XCTAssertTrue(restored.canRetry)
        fixture.writeStatus = 200
        let retried = await restored.reconcile(api: next, retry: true)
        XCTAssertTrue(retried)
        XCTAssertEqual(fixture.writes.map(\.method), ["PATCH", "PATCH"])
        XCTAssertEqual(fixture.writes.map(\.body), [frozen.body, frozen.body])
        XCTAssertEqual(frozen.body["amountCents"], .integer(1000))
        XCTAssertEqual(fixture.lookups, Array(repeating: frozen.operationId, count: 3))
        XCTAssertNil(fixture.mutation(next).pending)
        XCTAssertEqual(next.ledgerRevision, 1)
    }

    @MainActor func testReceiptArrivingBeforeRetryPreventsASecondDelete() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        let mutation = fixture.mutation(api)
        let deleted = await mutation.submit(.delete("t1"), fields: LedgerTransferFields(fixture.row), accountNames: "A → B", api: api)
        XCTAssertFalse(deleted)
        let pending = try XCTUnwrap(mutation.pending)
        XCTAssertEqual(fixture.writes.first?.body, .object(["operationId": .string(pending.operationId)]))
        fixture.receiptStatus = 200
        let confirmed = await mutation.reconcile(api: api, retry: true)
        XCTAssertTrue(confirmed)
        XCTAssertEqual(fixture.writes.map(\.method), ["DELETE"])
        XCTAssertEqual(fixture.lookups.count, 2)
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testLostDeleteUsesSameOperationAndRequires204() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        let mutation = fixture.mutation(api)
        fixture.writeStatus = 200
        fixture.overrideResponse = .null
        let deleted = await mutation.submit(.delete("t1"), fields: LedgerTransferFields(fixture.row), accountNames: "A → B", api: api)
        XCTAssertFalse(deleted)
        XCTAssertTrue(mutation.canRetry)
        let pending = try XCTUnwrap(mutation.pending)
        fixture.writeStatus = 204
        let retry = await mutation.reconcile(api: api, retry: true)
        XCTAssertTrue(retry)
        XCTAssertEqual(fixture.writes.map(\.body), [pending.body, pending.body])
        XCTAssertEqual(api.ledgerRevision, 1)
    }

    @MainActor func testLegacyTransferNeverRetriesEvenAfterServerUpgrade() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        fixture.capabilityStatus = 404
        let mutation = fixture.mutation(api)
        let first = await mutation.submit(.create, fields: LedgerTransferFields(fixture.row), accountNames: "A → B", api: api)
        XCTAssertFalse(first)
        XCTAssertFalse(mutation.canRetry)
        fixture.capabilityStatus = 200
        let restored = fixture.mutation(api)
        let missing = await restored.reconcile(api: api)
        XCTAssertFalse(missing)
        let retry = await restored.reconcile(api: api, retry: true)
        XCTAssertFalse(retry)
        XCTAssertEqual(fixture.writes.count, 1)
        XCTAssertTrue(restored.locked)
        restored.acknowledgeManualCheck(api: api)
        XCTAssertNil(fixture.mutation(api).pending)
        XCTAssertEqual(fixture.writes.count, 1)
    }

    @MainActor func testReceiptMustMatchAllFieldsAndFailedLookupsKeepOriginalRequest() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        fixture.writeStatus = 200
        fixture.overrideResponse = .object(["id": .string("wrong")])
        fixture.receiptStatus = 503
        let mutation = fixture.mutation(api)
        let result = await mutation.submit(.edit("t1"), fields: LedgerTransferFields(fixture.row), accountNames: "A → B", api: api)
        XCTAssertFalse(result)
        let original = try XCTUnwrap(mutation.pending)
        XCTAssertFalse(mutation.canRetry)
        fixture.receiptStatus = 200
        var row = original.fields.values
        row["id"] = .string("t1")
        row["updatedAt"] = .integer(1)
        var overrides: [[String: JSONValue]] = [
            ["operationId": .string(UUID().uuidString)], ["method": .string("POST")],
            ["resource": .string("/api/v1/transfers/wrong")], ["statusCode": .integer(201)], ["response": .null]
        ]
        for (name, value) in row where name != "updatedAt" {
            var wrong = row
            wrong[name] = value.intValue == nil ? .string("wrong") : .integer(2)
            overrides.append(["response": .object(wrong)])
        }
        for override in overrides {
            fixture.overrideReceipt = override
            let accepted = await mutation.reconcile(api: api)
            XCTAssertFalse(accepted)
            XCTAssertEqual(mutation.pending, original)
            XCTAssertFalse(mutation.canRetry)
        }
        fixture.overrideReceipt = [:]
        fixture.receiptStatus = 404
        let missing = await mutation.reconcile(api: api)
        XCTAssertFalse(missing)
        XCTAssertTrue(mutation.canRetry)
        fixture.capabilityStatus = 404
        let downgraded = await mutation.reconcile(api: api, retry: true)
        XCTAssertFalse(downgraded)
        XCTAssertFalse(mutation.canRetry)
        XCTAssertEqual(fixture.writes.count, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testTransferValidationReleasesRequestButRateLimitedRetryDoesNot() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        let mutation = fixture.mutation(api)
        let fields = LedgerTransferFields(fixture.row)
        fixture.writeStatus = 400
        let refused = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(refused)
        XCTAssertFalse(mutation.locked)
        XCTAssertTrue(fixture.lookups.isEmpty)
        fixture.writeStatus = 408
        let lost = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(lost)
        let frozen = try XCTUnwrap(mutation.pending)
        XCTAssertNotEqual(fixture.writes.first?.body, frozen.body)
        fixture.writeStatus = 429
        let limited = await mutation.reconcile(api: api, retry: true)
        XCTAssertFalse(limited)
        XCTAssertEqual(mutation.pending, frozen)
        XCTAssertEqual(fixture.writes.last?.body, frozen.body)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testAccountMismatchOrUnreadableCheckpointBlocksNewWrites() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        fixture.userID = "fixture-other"
        let mutation = fixture.mutation(api)
        let fields = LedgerTransferFields(fixture.row)
        let wrongUser = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(wrongUser)
        XCTAssertTrue(fixture.writes.isEmpty)
        fixture.userID = "fixture-owner"
        let first = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(first)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: nil).first)
        try Data("invalid fixture".utf8).write(to: file)
        let restored = fixture.mutation(api)
        XCTAssertTrue(restored.storageUnavailable)
        XCTAssertTrue(restored.unreadableRecord)
        let second = await restored.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(second)
        restored.acknowledgeUnreadableRecord(api: api)
        XCTAssertFalse(restored.locked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(fixture.writes.count, 1)
    }

    @MainActor func testExplicitCreateRetryKeepsOriginalBodyAndANewTransferUsesANewID() async throws {
        let fixture = LedgerTransferFixture()
        let api = try fixture.client()
        defer { fixture.cleanup(api) }
        let mutation = fixture.mutation(api)
        let fields = LedgerTransferFields(fixture.row)
        fixture.capabilityStatus = 503
        let unavailable = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(unavailable)
        XCTAssertTrue(fixture.writes.isEmpty)
        fixture.capabilityStatus = 200
        let first = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(first)
        let duplicate = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertFalse(duplicate)
        XCTAssertEqual(fixture.writes.count, 1)
        fixture.writeStatus = 201
        let retried = await mutation.reconcile(api: api, retry: true)
        XCTAssertTrue(retried)
        let another = await mutation.submit(.create, fields: fields, accountNames: "A → B", api: api)
        XCTAssertTrue(another)
        let bodies = fixture.writes.map(\.body)
        XCTAssertEqual(bodies.count, 3)
        guard bodies.count == 3 else { return }
        XCTAssertEqual(bodies[0], bodies[1])
        XCTAssertNotEqual(bodies[1]["operationId"], bodies[2]["operationId"])
        XCTAssertEqual(api.ledgerRevision, 2)
    }
}
