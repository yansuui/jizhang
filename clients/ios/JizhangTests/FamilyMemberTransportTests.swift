import Foundation
import XCTest
@testable import Jizhang

final class FamilyMemberTransportTests: LedgerBillTestCase {
    @MainActor func testOwnerInvitationUsesScopedTransportAndOnlyRefreshesSharedMembers() async throws {
        let owner = "10000000-0000-4000-8000-000000000001"
        let grant = "20000000-0000-4000-8000-000000000002"
        let space = "30000000-0000-4000-8000-000000000003"
        let target = "40000000-0000-4000-8000-000000000004"
        let invitation = "50000000-0000-4000-8000-000000000005"
        let api = try api(user: owner)
        defer { api.invalidate() }
        let session = api.familySession(for: owner)
        let directory = """
        {"userId":"\(owner)","spaces":[{"spaceId":"\(space)","name":"新账本","role":"owner",
         "grantId":"\(grant)","transferId":null}],"invitations":[]}
        """
        let members = """
        {"userId":"\(owner)","spaceId":"\(space)","grantId":"\(grant)",
         "members":[{"userId":"\(owner)","grantId":"\(grant)","role":"owner"}],"invitations":[],"transfer":null}
        """
        let path = "/api/v1/spaces/" + space
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.path == "/api/v1/spaces" { return try FamilySessionTests.reply(request, directory) }
            XCTAssertEqual(request.url?.path, path + "/members")
            XCTAssertEqual(request.url?.query, "grantId=" + grant)
            return try FamilySessionTests.reply(request, members)
        }
        session.begin()
        await session.setOnline(true)
        let item = try XCTUnwrap(session.directory?.spaces.first)
        await session.select(item, generation: session.generation)
        let current = try XCTUnwrap(session.current)
        let store = FamilyMemberStore(session: session, scope: current)
        await store.load()
        let change = try XCTUnwrap(store.prepare(.invite(target, .viewer)))
        let operationId = change.operationId
        let pending = """
        {"invitationId":"\(invitation)","role":"viewer","expiresAt":1956787200000,"recipientId":"\(target)"}
        """
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.path, path + "/members")
                XCTAssertEqual(request.url?.query, "grantId=" + grant)
                return try FamilySessionTests.reply(request, members.replacingOccurrences(of: "[]", with: "[\(pending)]"))
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, path + "/invitations")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Requested-With"), "fetch")
            XCTAssertEqual(try Self.body(request), .object([
                "expectedUserId": .string(owner), "grantId": .string(grant), "spaceId": .string(space),
                "operationId": .string(operationId), "recipientId": .string(target), "role": .string("viewer")
            ]))
            let sent = """
            {"userId":"\(owner)","spaceId":"\(space)","invitationId":"\(invitation)","role":"viewer","expiresAt":1956787200000}
            """
            return try FamilySessionTests.reply(request, sent, status: 201)
        }
        await store.confirm(change)
        XCTAssertEqual(store.directory?.invitations.first?.recipientId, target)
        XCTAssertTrue(session.isCurrent(current))
        XCTAssertEqual(api.ledgerRevision, 0)
        session.suspend()
        XCTAssertNil(store.directory)
        XCTAssertNil(store.notice)
    }

    @MainActor func testTransferResponseRequiresNewSelectionAndCannotReuseRecipientGrant() async throws {
        let user = FamilySessionTests.a, space = FamilySessionTests.b
        let oldGrant = FamilySessionTests.grant, newGrant = FamilySessionTests.other
        let transfer = FamilySessionTests.op
        let api = try api(user: user)
        defer { api.invalidate() }
        let session = api.familySession(for: user)
        let before = """
        {"userId":"\(user)","spaces":[{"spaceId":"\(space)","name":"共同开支","role":"viewer",
          "grantId":"\(oldGrant)","transferId":"\(transfer)"}],"invitations":[]}
        """
        let after = """
        {"userId":"\(user)","spaces":[{"spaceId":"\(space)","name":"共同开支","role":"owner",
          "grantId":"\(newGrant)","transferId":null}],"invitations":[]}
        """
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/spaces")
            return try FamilySessionTests.reply(request, before)
        }
        session.begin()
        await session.setOnline(true)
        let item = try XCTUnwrap(session.directory?.spaces.first)
        await session.select(item, generation: session.generation)
        let scope = try XCTUnwrap(session.current)
        let store = FamilyMemberStore(session: session, scope: scope)
        await store.load()
        let change = try XCTUnwrap(store.prepare(.acceptTransfer))
        let operationId = change.operationId
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.path, "/api/v1/spaces")
                return try FamilySessionTests.reply(request, after)
            }
            writes += 1
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/spaces/\(space)/actions")
            XCTAssertEqual(try Self.body(request), .object([
                "expectedUserId": .string(user), "grantId": .string(oldGrant), "spaceId": .string(space),
                "operationId": .string(operationId), "transferId": .string(transfer), "action": .string("accept-transfer")
            ]))
            return try FamilySessionTests.reply(request, """
            {"userId":"\(user)","spaceId":"\(space)","grantId":"\(newGrant)","role":"owner"}
            """)
        }
        await store.confirm(change)
        XCTAssertNil(session.current)
        XCTAssertFalse(session.isCurrent(scope))
        let refreshed = try XCTUnwrap(session.directory?.spaces.first)
        XCTAssertEqual(refreshed.grantId, newGrant)
        await session.select(refreshed, generation: session.generation)
        XCTAssertEqual(session.current?.role, .owner)
        await store.confirm(change)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
