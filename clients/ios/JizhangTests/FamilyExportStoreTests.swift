import Foundation
import XCTest
@testable import Jizhang

@MainActor private final class ExportSessionFixture: FamilyExportSession {
    var current: FamilyScope? = FamilyExportFixture.owner
    var callback: (@MainActor () -> Void)?
    var queries = [[String: String]]()
    var calls = [(operation: String, fields: [String: JSONValue])]()
    var page: (String?) throws -> FamilyAuditPage = { _ in try FamilyExportFixture.page([]) }
    var send: (String, Int) throws -> FamilyDownload = { operation, call in
        if call == 1 { return FamilyExportFixture.csv(operationId: operation) }
        return try FamilyExportFixture.metadata(operationId: operation)
    }

    func isCurrent(_ scope: FamilyScope) -> Bool { current == scope }
    func get<T: Decodable>(_ path: String, in scope: FamilyScope, query: [String: String]) async throws -> T {
        XCTAssertEqual(path, "/audit")
        XCTAssertEqual(current, scope)
        queries.append(query)
        let result = try page(query["cursor"])
        return try XCTUnwrap(result as? T)
    }
    func export(in scope: FamilyScope, fields: [String: JSONValue], operationId: String) async throws -> FamilyDownload {
        XCTAssertEqual(current, scope)
        calls.append((operationId, fields))
        return try send(operationId, calls.count)
    }
    func onClear(_ cleanup: @escaping @MainActor () -> Void) -> UUID { callback = cleanup; return UUID() }
    func removeCleanup(_ id: UUID) { callback = nil }
    func lock(_ message: String) { current = nil; callback?(); callback = nil }
}

final class FamilyExportStoreTests: XCTestCase {
    private typealias Fixture = FamilyExportFixture

    @MainActor func testConfirmationIsSingleUseAndOnlyVerifiedBytesReachSystemShare() async throws {
        let session = ExportSessionFixture()
        let store = FamilyExportStore(session: session, scope: Fixture.owner)
        await store.open()
        store.prepare(Fixture.range)
        XCTAssertTrue(session.calls.isEmpty)
        let original = try XCTUnwrap(store.pending)
        await store.confirm(original)
        await store.confirm(original)
        XCTAssertEqual(session.calls.map(\.operation), [original.operationId, original.operationId])
        XCTAssertEqual(session.calls.map(\.fields), [original.fields, original.fields])
        let share = try XCTUnwrap(store.share)
        XCTAssertEqual(share.read(), Fixture.csv().data)
        store.endSharing()
        XCTAssertNil(share.read())
        store.prepare(Fixture.range)
        XCTAssertNotEqual(try XCTUnwrap(store.pending).operationId, original.operationId)
        store.close()
        XCTAssertNil(store.pending)
        XCTAssertNil(session.callback)
    }

    @MainActor func testOldConfirmationCannotSubmitOrCancelAReplacement() async throws {
        let session = ExportSessionFixture()
        let store = FamilyExportStore(session: session, scope: Fixture.owner)
        await store.open()
        store.prepare(Fixture.range)
        let old = try XCTUnwrap(store.pending)
        store.cancelConfirmation(old)
        store.prepare(Fixture.range)
        let replacement = try XCTUnwrap(store.pending)
        XCTAssertNotEqual(old.operationId, replacement.operationId)

        await store.confirm(old)
        store.cancelConfirmation(old)
        XCTAssertEqual(store.pending, replacement)
        XCTAssertTrue(session.calls.isEmpty)
        await store.confirm(replacement)
        XCTAssertEqual(session.calls.map(\.operation), [replacement.operationId, replacement.operationId])
    }

    @MainActor func testClosingPageCancelsEitherDownloadOrReceiptWithoutClosingLedger() async throws {
        for stopAt in [1, 2] {
            let session = ExportSessionFixture()
            let store = FamilyExportStore(session: session, scope: Fixture.owner)
            session.send = { [weak store] operation, call in
                if call == stopAt {
                    store?.close()
                    XCTAssertTrue(Task.isCancelled)
                }
                if call == 1 { return Fixture.csv(operationId: operation) }
                return try Fixture.metadata(operationId: operation)
            }
            await store.open()
            store.prepare(Fixture.range)
            await store.confirm(try XCTUnwrap(store.pending))
            XCTAssertEqual(session.calls.count, stopAt)
            XCTAssertEqual(session.queries.count, 1)
            XCTAssertTrue(session.isCurrent(Fixture.owner))
            XCTAssertFalse(Task.isCancelled)
            XCTAssertFalse(store.busy)
            XCTAssertNil(store.share)
            XCTAssertNil(store.exportNotice)
        }
    }

    @MainActor func testDeliveryMustHaveFinishedAndRowCountMustMatchBeforeSharing() async throws {
        for (delivery, count) in [("started", 1), ("interrupted", 1), ("finished", 2), ("finished", 0)] {
            let session = ExportSessionFixture()
            session.send = { operation, call in
                if call == 1 { return Fixture.csv(operationId: operation) }
                return try Fixture.metadata(operationId: operation, delivery: delivery, count: count)
            }
            let store = FamilyExportStore(session: session, scope: Fixture.owner)
            await store.open()
            store.prepare(Fixture.range)
            await store.confirm(try XCTUnwrap(store.pending))
            XCTAssertNil(store.share)
            XCTAssertNotNil(store.exportNotice)
            XCTAssertEqual(session.calls.count, 2)
        }
    }

    @MainActor func testJSONReplayAndStatusCheckCannotReissueOrShareCSV() async throws {
        let session = ExportSessionFixture()
        session.page = { _ in try Fixture.page([Fixture.event(seq: 1, action: "export")]) }
        session.send = { operation, _ in try Fixture.metadata(operationId: operation) }
        let store = FamilyExportStore(session: session, scope: Fixture.owner)
        await store.open()
        store.prepare(Fixture.range)
        await store.confirm(try XCTUnwrap(store.pending))
        XCTAssertNil(store.share)
        XCTAssertEqual(session.calls.count, 1)
        let event = try XCTUnwrap(store.audit.items.first)
        session.send = { operation, _ in Fixture.csv(operationId: operation) }
        await store.check(event)
        XCTAssertEqual(session.calls.count, 2)
        XCTAssertEqual(session.calls.last?.operation, Fixture.operation)
        XCTAssertNil(store.share)
        XCTAssertNotNil(store.exportNotice)
    }

    @MainActor func testLockAndPageExitImmediatelyRevokeAnAlreadyPresentedShare() async throws {
        for lock in [true, false] {
            let session = ExportSessionFixture()
            session.page = { _ in try Fixture.page([Fixture.event(seq: 1)]) }
            let store = FamilyExportStore(session: session, scope: Fixture.owner)
            await store.open()
            store.prepare(Fixture.range)
            await store.confirm(try XCTUnwrap(store.pending))
            let share = try XCTUnwrap(store.share)
            var dismissed = false
            share.dismiss = { dismissed = true }
            if lock { session.lock("撤权") } else { store.close() }
            XCTAssertTrue(dismissed)
            XCTAssertNil(share.read())
            XCTAssertNil(store.share)
            XCTAssertNil(store.exportNotice)
            XCTAssertTrue(store.audit.items.isEmpty)
        }
    }

    @MainActor func testStaleGenerationOrUnexpectedHeadersStopBeforeFollowUp() async throws {
        for stale in [true, false] {
            let session = ExportSessionFixture()
            let owner = Fixture.owner
            session.send = { [weak session] operation, _ in
                if stale {
                    session?.lock("离开")
                    session?.current = FamilyScope(userId: owner.userId, spaceId: owner.spaceId, grantId: owner.grantId,
                                                   name: owner.name, role: .owner)
                }
                return Fixture.csv(operationId: stale ? operation : "wrong")
            }
            let store = FamilyExportStore(session: session, scope: owner)
            await store.open()
            store.prepare(Fixture.range)
            await store.confirm(try XCTUnwrap(store.pending))
            XCTAssertEqual(session.calls.count, 1)
            XCTAssertNil(store.share)
            XCTAssertNil(store.exportNotice)
            XCTAssertFalse(session.isCurrent(owner))
        }
    }

    @MainActor func testAuditVersionConflictRefreshesFirstPageOnce() async throws {
        let session = ExportSessionFixture()
        let cursor = "50." + String(repeating: "a", count: 43)
        var changed = false
        session.page = { token in
            if token != nil {
                changed = true
                throw APIError(status: 409, code: "SPACE_PAGE_CHANGED", message: "changed")
            }
            if changed { return try Fixture.page([Fixture.event(seq: 52)]) }
            return try Fixture.page((2...51).reversed().map { Fixture.event(seq: $0) }, cursor: cursor)
        }
        let store = FamilyExportStore(session: session, scope: Fixture.owner)
        await store.open()
        await store.loadMore()
        XCTAssertEqual(session.queries, [[:], ["cursor": cursor], [:]])
        XCTAssertEqual(store.audit.items.map(\.seq), [52])
        XCTAssertNil(store.audit.nextCursor)
    }
}
