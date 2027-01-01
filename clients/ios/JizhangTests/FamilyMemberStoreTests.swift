import Foundation
import XCTest
@testable import Jizhang

@MainActor private final class MemberSessionFixture: FamilyMemberAccess {
    var current: FamilyScope?
    var roster: FamilyMemberDirectory
    var onRead: (() -> Void)?
    var onWrite: (() async throws -> JSONValue)?
    var readCount = 0
    var writeCount = 0
    var lockMessage: String?
    var listMessage: String?
    private var cleanups: [UUID: @MainActor () -> Void] = [:]

    init(_ scope: FamilyScope, roster: FamilyMemberDirectory) {
        self.current = scope
        self.roster = roster
    }

    func isCurrent(_ scope: FamilyScope) -> Bool { current == scope }
    func onClear(_ cleanup: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        cleanups[id] = cleanup
        return id
    }

    func removeCleanup(_ id: UUID) { cleanups[id] = nil }

    private func clear() {
        current = nil
        let callbacks = cleanups.values
        cleanups.removeAll()
        for callback in callbacks { callback() }
    }

    func lock(_ message: String) {
        lockMessage = message
        clear()
    }

    func returnToList(_ message: String) async {
        listMessage = message
        clear()
    }

    func get<T: Decodable>(_ path: String, in scope: FamilyScope, query: [String: String]) async throws -> T {
        XCTAssertEqual(scope, current)
        XCTAssertEqual(path, "/members")
        XCTAssertTrue(query.isEmpty)
        readCount += 1
        onRead?()
        return try XCTUnwrap(roster as? T)
    }

    func write<T: Decodable>(_ path: String, in scope: FamilyScope, method: String, fields: [String: JSONValue],
                             operationId: String, status: Int) async throws -> T {
        XCTAssertEqual(scope, current)
        XCTAssertEqual(method, "POST")
        XCTAssertTrue(FamilyScope.isID(operationId))
        XCTAssertEqual(status, path == "/invitations" ? 201 : 200)
        writeCount += 1
        let result = try await onWrite?()
        return try XCTUnwrap(result as? T)
    }
}

final class FamilyMemberStoreTests: FamilyMemberTestCase {
    @MainActor func testOwnerRefreshesAfterWriteAndNeverReplaysConflict() async throws {
        let me = scope()
        let before = try roster()
        let session = MemberSessionFixture(me, roster: before)
        let store = FamilyMemberStore(session: session, scope: me)
        await store.load()
        let request = try XCTUnwrap(store.prepare(.remove(before.members[1])))
        session.onWrite = { throw APIError(status: 409, code: "SPACE_CONFLICT", message: "fixture") }
        await store.confirm(request)
        await store.confirm(request)
        XCTAssertNotNil(store.notice)
        XCTAssertEqual(session.readCount, 2)
        XCTAssertEqual(session.writeCount, 1)
        let retry = try XCTUnwrap(store.prepare(.remove(before.members[1])))
        XCTAssertNotEqual(retry.operationId, request.operationId)
        let removed = member
        session.roster = .init(members: [before.members[0]], invitations: before.invitations, transfer: nil)
        session.onWrite = { [weak store] in
            await store?.confirm(retry)
            return .object(["memberId": .string(removed), "removed": .bool(true)])
        }
        await store.confirm(retry)
        await store.confirm(retry)
        XCTAssertEqual(session.writeCount, 2)
        XCTAssertEqual(session.readCount, 3)
        XCTAssertEqual(store.directory?.members.count, 1)
        XCTAssertNil(store.prepare(.remove(before.members[1])))
        XCTAssertNotNil(store.prepare(.archive))
    }

    @MainActor func testManualRefreshInvalidatesUnconfirmedRequestEvenIfGrantIsUnchanged() async throws {
        let me = scope()
        let page = try roster()
        let session = MemberSessionFixture(me, roster: page)
        let store = FamilyMemberStore(session: session, scope: me)
        await store.load()
        let request = try XCTUnwrap(store.prepare(.changeRole(page.members[1], .editor)))
        await store.refresh()
        await store.confirm(request)
        XCTAssertEqual(session.writeCount, 0)
        XCTAssertEqual(store.directory?.members.count, 2)
        XCTAssertNil(session.lockMessage)
    }

    @MainActor func testCancelAndLockDiscardOwnerRosterAndPreparedRequests() async throws {
        let me = scope()
        let page = try roster()
        let session = MemberSessionFixture(me, roster: page)
        let store = FamilyMemberStore(session: session, scope: me)
        await store.load()
        let cancelled = try XCTUnwrap(store.prepare(.remove(page.members[1])))
        store.cancelConfirmation()
        await store.confirm(cancelled)
        XCTAssertEqual(session.writeCount, 0)
        XCTAssertNotNil(store.directory)
        let prepared = try XCTUnwrap(store.prepare(.revoke(page.invitations[0])))
        session.lock("fixture")
        XCTAssertNil(store.directory)
        XCTAssertNil(store.notice)
        XCTAssertFalse(store.busy)
        await store.confirm(prepared)
        XCTAssertEqual(session.writeCount, 0)
    }

    @MainActor func testPageExitDiscardsLateRosterEvenWithSameSelection() async throws {
        let me = scope()
        let page = try roster()
        let session = MemberSessionFixture(me, roster: page)
        let store = FamilyMemberStore(session: session, scope: me)
        session.onRead = { [weak store] in store?.close() }
        await store.load()
        XCTAssertNil(store.directory)
        XCTAssertEqual(session.current, me)
        XCTAssertNil(store.prepare(.remove(page.members[1])))
        session.onRead = nil
        await store.load()
        XCTAssertNotNil(store.directory)
        let prepared = try XCTUnwrap(store.prepare(.remove(page.members[1])))
        store.close()
        await store.load()
        await store.confirm(prepared)
        XCTAssertEqual(session.writeCount, 0)
        XCTAssertNil(session.lockMessage)
    }

    @MainActor func testLeavingDuringTransferLocksOldGrantAndDoesNotRetry() async throws {
        let me = scope(.editor, transferId: transfer)
        let session = MemberSessionFixture(me, roster: try roster())
        let store = FamilyMemberStore(session: session, scope: me)
        await store.load()
        let request = try XCTUnwrap(store.prepare(.acceptTransfer))
        let grant = newGrant
        session.onWrite = { [weak store] in
            store?.close()
            return .object(["role": .string("owner"), "grantId": .string(grant)])
        }
        await store.confirm(request)
        await store.confirm(request)
        XCTAssertNil(session.current)
        XCTAssertNotNil(session.lockMessage)
        XCTAssertNil(session.listMessage)
        XCTAssertFalse(store.busy)
        XCTAssertEqual(session.writeCount, 1)
        XCTAssertEqual(session.readCount, 0)
    }

    @MainActor func testNonownerNeverFetchesRosterAndReturnsToListAfterTransfer() async throws {
        let me = scope(.viewer, transferId: transfer)
        let session = MemberSessionFixture(me, roster: try roster())
        let store = FamilyMemberStore(session: session, scope: me)
        await store.load()
        XCTAssertNil(store.directory)
        XCTAssertNil(store.prepare(.invite(newcomer, .editor)))
        let grant = newGrant
        session.onWrite = { .object(["role": .string("owner"), "grantId": .string(grant)]) }
        let request = try XCTUnwrap(store.prepare(.acceptTransfer))
        await store.confirm(request)
        XCTAssertNotNil(session.listMessage)
        XCTAssertNil(store.prepare(.leave))
        XCTAssertEqual(session.readCount, 0)
        XCTAssertEqual(session.writeCount, 1)
    }

    @MainActor func testRepeatedSelectionDiscardsLateDirectoryAndLateFailure() async throws {
        let original = scope()
        let replacement = scope()
        let session = MemberSessionFixture(original, roster: try roster())
        let store = FamilyMemberStore(session: session, scope: original)
        session.onRead = { [weak session] in session?.current = replacement }
        await store.load()
        XCTAssertNil(store.directory)
        XCTAssertNil(store.prepare(.invite(newcomer, .viewer)))
        let nextStore = FamilyMemberStore(session: session, scope: replacement)
        session.onRead = nil
        await nextStore.load()
        let request = try XCTUnwrap(nextStore.prepare(.invite(newcomer, .viewer)))
        let selectedAgain = scope()
        session.onWrite = { [weak session] in
            session?.current = selectedAgain
            throw APIError.invalidResponse
        }
        await nextStore.confirm(request)
        XCTAssertNil(nextStore.notice)
        XCTAssertNil(nextStore.directory)
        XCTAssertNil(session.lockMessage)
        XCTAssertEqual(session.current, selectedAgain)
    }

    @MainActor func testMalformedRosterOrUnknownWriteResultClosesOldScope() async throws {
        let me = scope()
        let bad = FamilyMemberDirectory(members: [], invitations: [], transfer: nil)
        let session = MemberSessionFixture(me, roster: bad)
        let store = FamilyMemberStore(session: session, scope: me)
        await store.load()
        XCTAssertNotNil(session.lockMessage)
        XCTAssertNil(store.directory)
        let other = scope(.editor)
        let nextSession = MemberSessionFixture(other, roster: try roster())
        let leaving = FamilyMemberStore(session: nextSession, scope: other)
        await leaving.load()
        let request = try XCTUnwrap(leaving.prepare(.leave))
        nextSession.onWrite = { .object(["removed": .bool(false)]) }
        await leaving.confirm(request)
        await leaving.confirm(request)
        XCTAssertEqual(nextSession.writeCount, 1)
        XCTAssertNotNil(nextSession.lockMessage)
        XCTAssertNil(nextSession.listMessage)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension FamilyMemberStoreTests {
    @MainActor func testFamilyMembersAt375PointsWithPrivacyAndLargeText() async throws {
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous }
        for (name, current, hidden, dark) in [
            ("family-members-375", scope(), false, false),
            ("family-members-dark-large", scope(), false, true),
            ("family-members-private", scope(), true, true),
            ("family-members-transfer", scope(.viewer, transferId: transfer), false, true)
        ] {
            privacy.isBalanceHidden = hidden
            let session = MemberSessionFixture(current, roster: try roster(transferring: true))
            let readsRoster = !hidden && current.role == .owner
            let ready = readsRoster ? expectation(description: name) : nil
            session.onRead = { ready?.fulfill() }
            try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                            captureBottom: dark && readsRoster) {
                FamilyMemberScreen(session: session, scope: current)
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
            }
            XCTAssertEqual(session.readCount, readsRoster ? 1 : 0)
            XCTAssertEqual(session.writeCount, 0)
        }
    }
}
#endif
