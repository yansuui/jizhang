import Foundation
import XCTest
@testable import Jizhang

/// Use the actual client, private journal and shared stores together. Only the HTTP peer is simulated.
final class FamilyIntegrationTests: LedgerBillTestCase {
    private typealias Directory = FamilySessionTests
    private static let prefix = "/api/v1/spaces/" + Directory.a
    private static let savedId = "60000000-0000-4000-8000-000000000006"
    private static let scope = """
    "userId":"fixture","spaceId":"\(Directory.a)","grantId":"\(Directory.grant)"
    """

    private static func sharedReply(_ request: URLRequest, posted: Bool = true) throws -> (HTTPURLResponse, Data) {
        let path = try XCTUnwrap(request.url?.path)
        XCTAssertEqual(request.httpMethod, "GET")
        if path == "/api/v1/spaces" { return try Directory.reply(request, Directory.directoryJSON) }
        XCTAssertEqual(request.url?.query, "grantId=" + Directory.grant)
        let fields: String
        let cents = posted ? 1234 : 0
        switch path {
        case prefix + "/accounts":
            fields = """
            "revision":"page-\(cents)","totalBalanceCents":\(-cents),"items":[
              {"id":"cash","name":"共享现金","type":0,"balanceCents":\(-cents),"disabled":false,"updatedAt":1}]
            """
        case prefix + "/categories":
            fields = #""items":[{"id":"food","name":"餐饮","type":0,"updatedAt":1}]"#
        case prefix + "/transactions":
            let item = posted ? """
            {"id":"\(savedId)","type":0,"amountCents":1234,"date":1797000000000,"accountId":"cash",
             "categoryId":"food","note":"共同晚餐","updatedAt":3}
            """ : ""
            fields = """
            "revision":"page-\(cents)","items":[\(item)],"total":\(posted ? 1 : 0),"limit":50,"nextCursor":null,
            "summary":{"incomeCents":0,"expenseCents":\(cents),"surplusCents":\(-cents)}
            """
        case prefix + "/audit":
            fields = """
            "nextCursor":null,"items":[{"seq":1,"createdAt":1797000000000,"event":"transaction-created",
             "actorId":"\(Directory.op)","grantId":"\(Directory.grant)","resourceId":"\(savedId)","operationId":"\(Directory.b)"}]
            """
        default:
            XCTFail("Unexpected route outside the selected ledger")
            throw APIError.invalidPath
        }
        return try Directory.reply(request, "{\(scope),\(fields)}")
    }

    @MainActor private func select(_ session: FamilySession) async throws -> FamilyScope {
        let first = try XCTUnwrap(session.directory?.spaces.first)
        await session.select(first, generation: session.generation)
        return try XCTUnwrap(session.current)
    }

    @MainActor func testLostFamilyWriteNeverReplaysOrTouchesPersonalQueueTemplatesAndTransfers() async throws {
        let api = try api()
        defer { api.invalidate() }
        let personal = try XCTUnwrap(api.offlineBills)
        var options = try JSONDecoder().decode(LedgerOfflineOptions.self, from: Data(Self.choices.utf8))
        options.transferOperationVersion = 1
        var draft = LedgerTransactionDraft()
        draft.amount = "9.87"
        draft.categoryId = "food"
        draft.accountId = "cash"
        draft.note = "个人记录"
        let queued = try personal.store(draft, replacing: nil, options: options, confirmed: true, api: api)
        let template = try LedgerBillTemplate(name: "个人模板", draft: draft, metadata: options.metadata(ordinaryOnly: true))
        try personal.changeTemplate(nil, to: template, api: api)
        var transfer = LedgerTransferDraft()
        transfer.amount = "5.00"
        try personal.transfers.store(transfer, replacing: nil, options: options, confirmed: false, api: api)
        let transfers = personal.transfers.entries
        XCTAssertEqual(transfers.count, 1)

        var posted: JSONValue?
        var writes = 0, lookups = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "POST" {
                writes += 1
                XCTAssertEqual(request.url?.path, Self.prefix + "/transactions")
                let body = try Self.body(request)
                XCTAssertEqual(body["note"], .string("共同晚餐"))
                XCTAssertEqual(body["amountCents"], .integer(1234))
                XCTAssertEqual(body["spaceId"], .string(Directory.a))
                XCTAssertEqual(body["grantId"], .string(Directory.grant))
                XCTAssertEqual(body["expectedUserId"], .string("fixture"))
                XCTAssertNil(body.objectValue?["fundPurpose"])
                XCTAssertNotEqual(body["operationId"], .string(queued.id.uuidString.lowercased()))
                posted = body
                throw URLError(.networkConnectionLost)
            }
            if let posted, let operation = posted["operationId"].stringValue,
               request.url?.path == Self.prefix + "/operations/" + operation {
                lookups += 1
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.query, "grantId=" + Directory.grant)
                return try Directory.reply(request, """
                {\(Self.scope),"operationId":"\(operation)","method":"POST","resource":"\(Self.prefix)/transactions",
                 "statusCode":201,"committedAt":3,"response":{\(Self.scope),"id":"\(Self.savedId)","updatedAt":3,
                 "accountId":"cash","categoryId":"food","note":"共同晚餐","amountCents":1234,"date":1797000000000,"type":0}}
                """)
            }
            return try Self.sharedReply(request, posted: posted != nil)
        }
        let session = api.familySession(for: "fixture")
        session.begin()
        await session.setOnline(true)
        let original = try await select(session)
        let first = FamilyBillStore(session: session, scope: original)
        await first.open()
        let book = try XCTUnwrap(first.book)
        XCTAssertEqual(book.total, 0)
        var shared = FamilyBillDraft(book: book)
        shared.amount = "12.34"
        shared.date = Date(timeIntervalSince1970: 1797000000)
        shared.categoryId = "food"
        shared.note = "共同晚餐"
        let change = try XCTUnwrap(FamilyBillChange(book: book, values: try shared.values()))
        XCTAssertEqual(writes, 0)
        await first.confirm(change)
        XCTAssertNil(session.current)
        XCTAssertNil(first.book)
        XCTAssertTrue(api.hasSession)
        await session.returnToList("")
        let restored = try await select(session)
        let next = FamilyBillStore(session: session, scope: restored)
        await next.open()
        XCTAssertFalse(next.writable)
        await next.confirm(change)
        let ticket = try XCTUnwrap(session.billReceipts.pending(in: restored))
        XCTAssertEqual(ticket, change.ticket)
        await next.check(ticket)
        await next.check(ticket)
        XCTAssertTrue(next.writable)
        XCTAssertEqual(next.book?.accounts.totalBalanceCents, -1234)
        XCTAssertEqual(next.book?.total, 1)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(lookups, 1)
        session.close()
        XCTAssertNil(next.book)
        XCTAssertTrue(api.offlineBills === personal)
        XCTAssertEqual(personal.items.map(\.id), [queued.id])
        XCTAssertEqual(personal.items.first?.status, .queued)
        XCTAssertEqual(personal.items.first?.request, queued.request)
        XCTAssertEqual(personal.templates, [template])
        XCTAssertEqual(personal.transfers.entries, transfers)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testGrantRotationWhileCheckingExportDiscardsBytesAndKeepsPrivateSession() async throws {
        let api = try api()
        defer { api.invalidate() }
        let session = api.familySession(for: "fixture")
        var registration: JSONValue?
        var sends = 0
        CoreMockURLProtocol.setHandler { request in
            guard request.url?.path == Self.prefix + "/exports" else { return try Self.sharedReply(request) }
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try Self.body(request)
            sends += 1
            if let registration {
                XCTAssertEqual(body, registration)
                return try Directory.reply(request, #"{"error":{"code":"SPACE_GRANT_CHANGED"}}"#, status: 409)
            }
            registration = body
            let headers = [
                "Cache-Control": "no-store", "Content-Type": "text/csv; charset=utf-8",
                "X-User-Id": "fixture", "X-Space-Id": Directory.a, "X-Grant-Id": Directory.grant,
                "X-Operation-Id": try XCTUnwrap(body["operationId"].stringValue)
            ]
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
                                                       httpVersion: nil, headerFields: headers))
            let csv = "\u{FEFF}id,date,type,amountCents,accountName,categoryName\n\(Self.savedId),1797000000000,0,1234,现金,餐饮"
            return (response, Data(csv.utf8))
        }
        session.begin()
        await session.setOnline(true)
        let scope = try await select(session)
        let store = FamilyExportStore(session: session, scope: scope)
        await store.open()
        XCTAssertEqual(store.audit.items.count, 1)
        store.prepare(try XCTUnwrap(FamilyExportRange(fromDay: "2026-12-01", toDay: "2027-01-01")))
        let request = try XCTUnwrap(store.pending)
        await store.confirm(request)
        await store.confirm(request)
        XCTAssertEqual(sends, 2)
        XCTAssertNil(store.share)
        XCTAssertNil(store.pending)
        XCTAssertTrue(store.audit.items.isEmpty)
        XCTAssertNil(session.current)
        XCTAssertTrue(api.hasSession)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testServerDenialClearsSharedViewsWithoutEndingPersonalSession() async throws {
        let api = try api()
        defer { api.invalidate() }
        let session = api.familySession(for: "fixture")
        for status in [403, 404, 503] {
            CoreMockURLProtocol.setHandler { try Self.sharedReply($0) }
            session.begin()
            await session.setOnline(true)
            let scope = try await select(session)
            let bills = FamilyBillStore(session: session, scope: scope)
            await bills.open()
            let audit = FamilyExportStore(session: session, scope: scope)
            await audit.open()
            XCTAssertEqual(bills.book?.total, 1)
            XCTAssertEqual(audit.audit.items.count, 1)
            CoreMockURLProtocol.setHandler { try Directory.reply($0, "{}", status: status) }
            await bills.refresh()
            XCTAssertNil(bills.book)
            XCTAssertTrue(audit.audit.items.isEmpty)
            XCTAssertNil(session.current)
            XCTAssertNil(session.directory)
            XCTAssertTrue(api.hasSession)
        }
    }

    @MainActor func testChangingServerWithSameUserAndLedgerIdentifiersCannotReuseSelection() async throws {
        let first = try api()
        let second = try api(port: ":8443")
        defer { first.invalidate(); second.invalidate() }
        CoreMockURLProtocol.setHandler { try Self.sharedReply($0) }
        let original = first.familySession(for: "fixture")
        original.begin()
        await original.setOnline(true)
        let scope = try await select(original)
        let oldBills = FamilyBillStore(session: original, scope: scope)
        await oldBills.open()
        XCTAssertEqual(oldBills.book?.total, 1)
        first.invalidate()
        XCTAssertNil(first.family)
        XCTAssertNil(oldBills.book)
        let replacement = second.familySession(for: "fixture")
        replacement.begin()
        await replacement.setOnline(true)
        let current = try await select(replacement)
        XCTAssertNotEqual(original.server, replacement.server)
        XCTAssertFalse(original.isCurrent(scope))
        XCTAssertFalse(replacement.isCurrent(scope))
        XCTAssertTrue(replacement.isCurrent(current))
        await oldBills.open()
        XCTAssertNil(oldBills.book)
        try second.clearStoredSession()
        XCTAssertNil(replacement.current)
        XCTAssertNil(second.family)
    }

    @MainActor func testDiscoveryThatOutlivesItsAuthorizationWindowNeverUnlocks() async throws {
        let api = try api()
        defer { api.invalidate() }
        let start = ContinuousClock.now
        var firstRead = true
        let session = FamilySession(api: api, userId: "fixture") {
            defer { firstRead = false }
            return firstRead ? start : start.advanced(by: .seconds(30))
        }
        CoreMockURLProtocol.setHandler { try Self.sharedReply($0) }
        session.begin()
        await session.setOnline(true)
        XCTAssertNil(session.directory)
        XCTAssertNil(session.current)
        XCTAssertFalse(session.busy)
        XCTAssertTrue(api.hasSession)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension FamilyIntegrationTests {
    @MainActor func testFamilyBillsAndAuditAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let session = api.familySession(for: "fixture")
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { api.invalidate(); privacy.isBalanceHidden = previous }
        CoreMockURLProtocol.setHandler { try Self.sharedReply($0) }
        session.begin()
        await session.setOnline(true)
        let scope = try await select(session)
        for audit in [false, true] {
            for (suffix, hidden, dark) in [("375", false, false), ("dark-large", false, true), ("hidden", true, true)] {
                privacy.isBalanceHidden = hidden
                let name = (audit ? "family-audit-" : "family-bills-") + suffix
                let ready = hidden ? nil : expectation(description: name)
                CoreMockURLProtocol.setHandler { request in
                    let response = try Self.sharedReply(request)
                    if request.url?.path.hasSuffix(audit ? "/audit" : "/transactions") == true { ready?.fulfill() }
                    return response
                }
                try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                                captureBottom: dark && !hidden) {
                    Group {
                        if audit { FamilyExportsView(session: session, scope: scope) }
                        else { FamilyBillsView(session: session, scope: scope) }
                    }
                    .environment(\.scenePhase, .active)
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
                }
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
#endif
