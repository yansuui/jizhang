import Foundation
import XCTest
@testable import Jizhang

final class FamilySessionTests: LedgerBillTestCase {
    static let a = "10000000-0000-4000-8000-000000000001"
    static let b = "20000000-0000-4000-8000-000000000002"
    static let grant = "30000000-0000-4000-8000-000000000003"
    static let other = "40000000-0000-4000-8000-000000000004"
    static let op = "50000000-0000-4000-8000-000000000005"
    static let directoryJSON = """
    {"userId":"fixture","spaces":[
      {"spaceId":"\(a)","name":"家庭 A","role":"owner","grantId":"\(grant)","transferId":null},
      {"spaceId":"\(b)","name":"家庭 B","role":"viewer","grantId":"\(other)","transferId":null}
    ],"invitations":[]}
    """
    static let accountJSON = """
    {"userId":"fixture","spaceId":"\(a)","grantId":"\(grant)","items":[],"totalBalanceCents":0}
    """

    static func reply(_ request: URLRequest, _ json: String, status: Int = 200,
                      cache: String = "no-store") throws -> (HTTPURLResponse, Data) {
        let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: status,
            httpVersion: nil, headerFields: ["Content-Type": "application/json", "Cache-Control": cache]))
        return (response, Data(json.utf8))
    }

    @MainActor private func open(_ api: APIClient) async throws -> (FamilySession, FamilyScope) {
        let session = api.familySession(for: "fixture")
        session.begin()
        await session.setOnline(true)
        let item = try XCTUnwrap(session.directory?.spaces.first)
        await session.select(item, generation: session.generation)
        return (session, try XCTUnwrap(session.current))
    }

    static func invitationList(expires: Int64 = 4_102_444_800_000) -> String {
        """
        {"userId":"fixture","spaces":[],"invitations":[
          {"spaceId":"\(b)","name":"共同开支","role":"editor","invitationId":"\(op)","expiresAt":\(expires)}]}
        """
    }

    @MainActor func testCreateRequiresLiveDirectoryAndDoesNotSelectOrRepeat() async throws {
        let api = try api()
        defer { api.invalidate() }
        let session = api.familySession(for: "fixture")
        var writes = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.reply(request, Self.directoryJSON) }
            writes += 1
            let body = try Self.body(request)
            XCTAssertEqual(body["name"], .string("家庭新账"))
            XCTAssertEqual(body["expectedUserId"], .string("fixture"))
            XCTAssertTrue(FamilyScope.isID(body["operationId"].stringValue ?? ""))
            return try Self.reply(request, """
            {"userId":"fixture","spaceId":"\(Self.a)","grantId":"\(Self.grant)","role":"owner","name":"家庭新账"}
            """, status: 201)
        }
        session.begin()
        await session.setOnline(true)
        let old = session.generation
        for invalid in ["   ", String(repeating: "家", count: 65), "A\nB"] {
            await session.create(name: invalid, generation: old)
        }
        XCTAssertEqual(writes, 0)
        await session.create(name: " 家庭新账 ", generation: old)
        await session.create(name: "家庭新账", generation: old)
        XCTAssertEqual(writes, 1)
        XCTAssertNil(session.current)
        XCTAssertNotNil(session.directory)
        XCTAssertTrue(session.message.contains("已创建"))
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testAcceptDeclineAndExpiryRequireExactInvitationAndGeneration() async throws {
        let api = try api()
        defer { api.invalidate() }
        let session = api.familySession(for: "fixture")
        for action in ["accept", "decline", "expired"] {
            var posts = 0
            CoreMockURLProtocol.setHandler { request in
                if request.httpMethod == "GET" {
                    return try Self.reply(request, action == "expired" ? Self.invitationList(expires: 1) : Self.invitationList())
                }
                posts += 1
                XCTAssertEqual(request.url?.path, "/api/v1/spaces/\(Self.b)/invitations/\(Self.op)/actions")
                let body = try Self.body(request)
                XCTAssertEqual(body["expectedUserId"], .string("fixture"))
                XCTAssertEqual(body["action"], .string(action))
                XCTAssertEqual(body["invitationId"], .string(Self.op))
                XCTAssertEqual(body["spaceId"], .string(Self.b))
                let result = action == "accept" ? "\"role\":\"editor\",\"grantId\":\"\(Self.other)\"" :
                    "\"invitationId\":\"\(Self.op)\",\"state\":\"declined\""
                return try Self.reply(request, "{\"userId\":\"fixture\",\"spaceId\":\"\(Self.b)\",\(result)}")
            }
            session.begin()
            await session.setOnline(true)
            let ticket = session.generation
            let invite = try XCTUnwrap(session.directory?.invitations.first)
            await session.respond(to: invite, accept: action == "accept", generation: ticket)
            await session.respond(to: invite, accept: true, generation: ticket)
            XCTAssertEqual(posts, action == "expired" ? 0 : 1)
            XCTAssertNotEqual(session.generation, ticket)
            XCTAssertTrue(session.message.contains(action == "expired" ? "已到期" : (action == "accept" ? "已加入" : "已拒绝")))
            XCTAssertNil(session.current)
        }
    }

    @MainActor func testRejectsForeignPathsReservedFieldsAndMalformedOperationBeforeSending() async throws {
        let api = try api()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON) }
        let (session, scope) = try await open(api)
        CoreMockURLProtocol.setHandler { _ in XCTFail("Should reject before sending"); throw URLError(.badURL) }
        for (path, query) in [("/accounts", ["grantId": Self.other]), ("/transactions", ["expectedUserId": "other"]),
                              ("/accounts", ["cursor": "1"]), ("/../accounts", [:]), ("/members?grantId=other", [:]),
                              ("/accounts/", [:]), ("/operations/not-an-id", [:]), ("/exports", [:])] {
            do {
                let _: JSONValue = try await session.get(path, in: scope, query: query)
                XCTFail("Unexpected request")
            } catch let error as APIError { XCTAssertEqual(error, .invalidPath) }
        }
        for key in ["expectedUserId", "grantId", "spaceId", "operationId", "userId", "invalidID"] {
            do {
                let _: JSONValue = try await session.write("/transactions", in: scope,
                    fields: [key: .string(Self.other)], operationId: key == "invalidID" ? Self.op.replacingOccurrences(of: "4000", with: "0000") : Self.op)
                XCTFail("Unexpected mutation")
            } catch let error as APIError { XCTAssertEqual(error, .invalidPath) }
        }
        XCTAssertTrue(session.isCurrent(scope))
    }

    @MainActor func testReconnectLockAndAccountReplacementNeverResumeOldSelection() async throws {
        let api = try api()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON) }
        let (session, old) = try await open(api)
        await session.setOnline(false)
        XCTAssertNil(session.current)
        await session.setOnline(true)
        XCTAssertNotNil(session.directory)
        XCTAssertNil(session.current)
        let item = try XCTUnwrap(session.directory?.spaces.first)
        await session.select(item, generation: session.generation)
        XCTAssertFalse(session.isCurrent(old))
        session.suspend()
        XCTAssertNil(session.current)
        session.begin()
        await session.setOnline(true)
        XCTAssertNotNil(session.directory)
        let replacement = api.familySession(for: "other")
        XCTAssertFalse(session === replacement)
        XCTAssertNil(session.directory)
        session.begin()
        await session.setOnline(true)
        XCTAssertNil(session.directory)
        replacement.begin()
        await replacement.setOnline(true)
        XCTAssertNil(replacement.directory)
    }

    @MainActor func testOfflineAndCachedIdentitiesCannotOpenSharedContent() async throws {
        let api = try api()
        defer { api.invalidate() }
        let session = api.familySession(for: "fixture")
        CoreMockURLProtocol.setHandler { _ in XCTFail("No request before connectivity"); throw URLError(.notConnectedToInternet) }
        session.begin()
        await session.setOnline(false)
        XCTAssertNil(session.directory)
        XCTAssertNil(session.current)
        CoreMockURLProtocol.setHandler { request in
            try Self.reply(request, Self.directoryJSON.replacingOccurrences(of: "fixture", with: "someone-else"))
        }
        await session.setOnline(true)
        XCTAssertNil(session.directory)
        XCTAssertNil(session.current)
        XCTAssertTrue(api.hasSession)
        CoreMockURLProtocol.setHandler { try Self.reply($0, "{}", status: 404) }
        await session.returnToList("")
        XCTAssertNil(session.directory)
        XCTAssertFalse(session.message.isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testSelectionRequiresNewGrantCheckAndRejectsOldGenerationAfterABA() async throws {
        let api = try api()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/spaces")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
            return try Self.reply(request, Self.directoryJSON)
        }
        let (session, original) = try await open(api)
        var cleared = 0
        _ = session.onClear { cleared += 1 }
        await session.returnToList("")
        let list = try XCTUnwrap(session.directory)
        let ticket = session.generation
        await session.select(list.spaces[1], generation: ticket)
        XCTAssertEqual(session.current?.spaceId, Self.b)
        await session.select(list.spaces[0], generation: ticket)
        XCTAssertEqual(session.current?.spaceId, Self.b)
        await session.returnToList("")
        await session.select(list.spaces[0], generation: session.generation)
        XCTAssertEqual(session.current?.spaceId, Self.a)
        XCTAssertFalse(session.isCurrent(original))
        XCTAssertEqual(cleared, 1)
        do {
            let _: JSONValue = try await session.get("/accounts", in: original)
            XCTFail("Stale scope was reused")
        } catch is CancellationError {}
        XCTAssertNotNil(session.current)
        await session.returnToList("")
        CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON.replacingOccurrences(of: Self.grant, with: Self.op)) }
        await session.select(list.spaces[0], generation: session.generation)
        XCTAssertNil(session.current)
        XCTAssertNil(session.directory)
    }

    @MainActor func testAuthorizationExpiryRotationAndLossClearSensitiveViews() async throws {
        let api = try api()
        defer { api.invalidate() }
        var instant = ContinuousClock.now
        let session = FamilySession(api: api, userId: "fixture", now: { instant })
        session.begin()
        CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON) }
        await session.setOnline(true)
        instant = instant.advanced(by: .seconds(31))
        session.expireIfNeeded()
        XCTAssertNil(session.directory)
        await session.returnToList("")
        let item = try XCTUnwrap(session.directory?.spaces.first)
        await session.select(item, generation: session.generation)
        let old = try XCTUnwrap(session.current)
        var cleared = false
        _ = session.onClear { cleared = true }
        CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON.replacingOccurrences(of: Self.grant, with: Self.op)) }
        await session.revalidate()
        XCTAssertTrue(cleared)
        XCTAssertFalse(session.isCurrent(old))
        XCTAssertNil(session.directory)
        await session.returnToList("")
        XCTAssertNotNil(session.directory)
        session.suspend()
        XCTAssertNil(session.directory)
        await session.setOnline(true)
        XCTAssertNil(session.current)
        await session.setOnline(false)
        XCTAssertNil(session.directory)
    }

    @MainActor func testSharedReadAndWriteBindGrantAndNeverChangePersonalRevision() async throws {
        let api = try api()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON) }
        let (session, scope) = try await open(api)
        let apiURL = api.baseURL.absoluteString
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.absoluteString, apiURL + "/api/v1/spaces/\(Self.a)/accounts?grantId=\(Self.grant)")
            return try Self.reply(request, Self.accountJSON)
        }
        let accounts: JSONValue = try await session.get("/accounts", in: scope)
        XCTAssertEqual(accounts["totalBalanceCents"], .integer(0))
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/spaces/\(Self.a)/transactions/\(Self.other)")
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Requested-With"), "fetch")
            let body = try Self.body(request)
            XCTAssertEqual(body["grantId"], .string(Self.grant))
            XCTAssertEqual(body["spaceId"], .string(Self.a))
            XCTAssertEqual(body["expectedUserId"], .string("fixture"))
            XCTAssertEqual(body["operationId"], .string(Self.op))
            XCTAssertEqual(body["expectedUpdatedAt"], .integer(50))
            return try Self.reply(request, """
            {"userId":"fixture","spaceId":"\(Self.a)","grantId":"\(Self.grant)","id":"\(Self.other)","deleted":true}
            """)
        }
        let result: JSONValue = try await session.write("/transactions/\(Self.other)", in: scope, method: "DELETE",
            fields: ["transactionId": .string(Self.other), "expectedUpdatedAt": .integer(50)], operationId: Self.op)
        XCTAssertEqual(result["deleted"], .bool(true))
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testWrongResponseScopeOrCachePolicyLocksOnlyFamily() async throws {
        let api = try api()
        defer { api.invalidate() }
        for field in ["fixture", Self.a, Self.grant, "cache"] {
            CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON) }
            let (session, scope) = try await open(api)
            CoreMockURLProtocol.setHandler { request in
                try Self.reply(request, Self.accountJSON.replacingOccurrences(of: field, with: Self.op),
                               cache: field == "cache" ? "public" : "no-store")
            }
            do {
                let _: JSONValue = try await session.get("/accounts", in: scope)
                XCTFail("Invalid authority accepted")
            } catch {}
            XCTAssertNil(session.current)
            XCTAssertTrue(api.hasSession)
        }
    }

    @MainActor func testReceiptMissingRechecksMembershipAndExpiredSessionSignsOut() async throws {
        let api = try api()
        defer { api.invalidate() }
        CoreMockURLProtocol.setHandler { try Self.reply($0, Self.directoryJSON) }
        let (session, scope) = try await open(api)
        var rechecked = false
        CoreMockURLProtocol.setHandler { request in
            if request.url?.path == "/api/v1/spaces" {
                rechecked = true
                return try Self.reply(request, Self.directoryJSON)
            }
            return try Self.reply(request, #"{"error":{"code":"NOT_FOUND"}}"#, status: 404)
        }
        do {
            let _: JSONValue = try await session.get("/operations/\(Self.op)", in: scope)
            XCTFail("Missing receipt returned success")
        } catch let error as APIError { XCTAssertEqual(error.status, 404) }
        XCTAssertTrue(rechecked)
        XCTAssertTrue(session.isCurrent(scope))
        var signedOut = false
        api.onUnauthorized = { signedOut = true }
        CoreMockURLProtocol.setHandler { try Self.reply($0, "{}", status: 401) }
        _ = try? await session.get("/accounts", in: scope) as JSONValue
        XCTAssertTrue(signedOut)
        XCTAssertNil(session.current)
        XCTAssertFalse(api.hasSession)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension FamilySessionTests {
    @MainActor func testFamilyDirectoryAt375PointsWithInvitesPrivacyAndLargeText() async throws {
        let api = try api()
        let session = api.familySession(for: "fixture")
        let privacy = HomePrivacyStore.shared
        let original = privacy.isBalanceHidden
        defer { api.invalidate(); privacy.isBalanceHidden = original }
        for (name, content, dark, hidden) in [
            ("family-ledger-375", Self.directoryJSON, false, false),
            ("family-ledger-invite-large-dark", Self.invitationList(), true, false),
            ("family-ledger-hidden", Self.directoryJSON, true, true),
            ("family-ledger-empty", #"{"userId":"fixture","spaces":[],"invitations":[]}"#, false, false)
        ] {
            CoreMockURLProtocol.setHandler { try Self.reply($0, content) }
            session.begin()
            await session.setOnline(true)
            XCTAssertNotNil(session.directory)
            privacy.isBalanceHidden = hidden
            try await captureJizhangPreview(name, appearance: dark ? .dark : .light, captureBottom: !hidden) {
                FamilyLedgerScreen(session: session, ticket: session.generation)
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
            }
        }
    }
}
#endif
