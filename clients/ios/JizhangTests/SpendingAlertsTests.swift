import Foundation
import XCTest
@testable import Jizhang

final class SpendingAlertsTests: XCTestCase {
    static let page = """
    {"userId":"fixture","month":"2026-12","revision":3,"snapshot":"snapshot-1","offset":0,"limit":50,"total":4,
     "settings":{"enabled":true,"largeCents":100000,"duplicateMinutes":5,"spikePercent":200,"budgetPercent":80},
     "items":[
      {"id":"pair","kind":"duplicate","amountCents":3500,"baselineCents":null,"categoryId":"food","categoryName":"餐饮",
       "transactions":[
        {"id":"new","date":1796054460000,"amountCents":3500,"accountName":"日常账户","categoryName":"餐饮"},
        {"id":"old","date":1796054220000,"amountCents":3500,"accountName":"日常账户","categoryName":"餐饮"}]},
      {"id":"big","kind":"large","amountCents":120000,"baselineCents":100000,"categoryId":"home","categoryName":"家居",
       "transactions":[{"id":"desk","date":1797307200000,"amountCents":120000,"accountName":"日常账户","categoryName":"家居"}]},
      {"id":"rise","kind":"spike","amountCents":56000,"baselineCents":25000,"categoryId":"food","categoryName":"餐饮",
       "transactions":[
        {"id":"food3","date":1797307200000,"amountCents":4000,"accountName":"现金","categoryName":"餐饮"},
        {"id":"food2","date":1797207000000,"amountCents":2500,"accountName":"现金","categoryName":"餐饮"},
        {"id":"new","date":1796054460000,"amountCents":3500,"accountName":"日常账户","categoryName":"餐饮"}]},
      {"id":"limit","kind":"budget","amountCents":176000,"baselineCents":220000,"categoryId":null,"categoryName":null,
       "transactions":[
        {"id":"desk","date":1797307200000,"amountCents":120000,"accountName":"日常账户","categoryName":"家居"},
        {"id":"food3","date":1797307200000,"amountCents":4000,"accountName":"现金","categoryName":"餐饮"},
        {"id":"food2","date":1797207000000,"amountCents":2500,"accountName":"现金","categoryName":"餐饮"}]}
     ]}
    """
    static let empty = """
    {"userId":"fixture","month":"2026-12","revision":0,"snapshot":"none","offset":0,"limit":50,"total":0,"items":[],
     "settings":{"enabled":true,"largeCents":100000,"duplicateMinutes":5,"spikePercent":200,"budgetPercent":80}}
    """

    private func decode(_ json: String = page) throws -> SpendingAlertsPage {
        try JSONDecoder().decode(SpendingAlertsPage.self, from: Data(json.utf8))
    }

    func testBeijingMonthCrossingAndAllFourKindsValidateOriginals() throws {
        let value = try decode()
        XCTAssertTrue(value.valid(month: "2026-12", user: "fixture"))
        XCTAssertEqual(value.items.map(\.kind), [.duplicate, .large, .spike, .budget])
        XCTAssertEqual(value.items[0].transactions.map(\.id), ["new", "old"])
        XCTAssertTrue(try decode(Self.empty).valid())
        XCTAssertFalse(try decode(Self.empty.replacingOccurrences(of: "2026-12", with: "2026-XX")).valid())
        XCTAssertTrue(try decode(Self.page.replacingOccurrences(of: #""baselineCents":220000"#, with: #""baselineCents":0"#)).valid())
        XCTAssertFalse(value.valid(month: "2026-11"))
        XCTAssertFalse(value.valid(user: "another"))
        XCTAssertFalse(value.valid(offset: 50))
    }

    func testInvalidSamplesThresholdsAndOwnersFailClosed() throws {
        for (old, replacement) in [
            ("2026-12", "2026-13"), ("fixture", ""), ("snapshot-1", ""), (#""total":4"#, #""total":3"#),
            (#""enabled":true"#, #""enabled":false"#), (#""largeCents":100000"#, #""largeCents":null"#),
            (#""duplicateMinutes":5"#, #""duplicateMinutes":61"#), ("1796054220000", "1796054159999"),
            ("1796054460000", "1796054399999"), (#""id":"old""#, #""id":"new""#),
            ("120000", "99999"), ("25000", "28001"), (#""baselineCents":220000"#, #""baselineCents":220001"#),
            ("176000", "9007199254740992"),
            (#""id":"limit""#, #""id":"pair""#), (#""categoryId":null"#, #""categoryId":"food""#)
        ] {
            XCTAssertFalse(try decode(Self.page.replacingOccurrences(of: old, with: replacement)).valid(), old)
        }
        XCTAssertThrowsError(try decode(Self.page.replacingOccurrences(of: #""largeCents":100000,"#, with: "")))
    }

    func testSettingsUseExactCentsAndExplicitNullForDisabledRules() throws {
        let page = try decode()
        var draft = SpendingAlertDraft(page.settings)
        draft.large = "90071992547409.91"
        draft.duplicate = "60"
        draft.spike = "101"
        draft.budget = "100"
        XCTAssertEqual(try draft.validated().largeCents, 9_007_199_254_740_991)
        for invalid in ["", "0", "1.001", "90071992547409.92", "1e3"] {
            draft.large = invalid
            XCTAssertThrowsError(try draft.validated())
        }
        draft.largeOn = false
        draft.duplicate = "0"
        XCTAssertThrowsError(try draft.validated())
        draft.duplicateOn = false
        draft.spike = "100"
        XCTAssertThrowsError(try draft.validated())
        draft.spikeOn = false
        draft.budget = "101"
        XCTAssertThrowsError(try draft.validated())
        draft.budgetOn = false
        let change = SpendingAlertWrite(page, .settings(try draft.validated()))
        XCTAssertEqual(change.path, "/spending-alerts/settings")
        for key in ["largeCents", "duplicateMinutes", "spikePercent", "budgetPercent"] {
            XCTAssertEqual(change.body["settings"].objectValue?[key], .null)
        }
        draft.enabled = false
        let off = try draft.validated()
        XCTAssertFalse(off.enabled)
        XCTAssertEqual(off.largeCents, page.settings.largeCents)
    }

    func testIgnoreIsBoundToUserMonthRevisionAndOneVisibleAlert() throws {
        let page = try decode()
        let ignore = SpendingAlertWrite(page, .ignore("pair"))
        XCTAssertEqual(ignore.path, "/spending-alerts/ignore")
        XCTAssertEqual(ignore.body, .object(["expectedUserId": .string("fixture"), "month": .string("2026-12"),
                                             "expectedRevision": .integer(3), "alertId": .string("pair")]))
        XCTAssertTrue(ignore.applies(to: SpendingAlertsList(page)))
        XCTAssertFalse(SpendingAlertWrite(page, .ignore("gone")).applies(to: SpendingAlertsList(page)))
        XCTAssertFalse(ignore.accepts(page))
        let updated = Self.empty.replacingOccurrences(of: #""revision":0"#, with: #""revision":4"#)
        XCTAssertTrue(try ignore.accepts(decode(updated)))
        XCTAssertFalse(try ignore.accepts(decode(updated.replacingOccurrences(of: "fixture", with: "other"))))
        XCTAssertFalse(try ignore.accepts(decode(Self.page.replacingOccurrences(of: #""revision":3"#, with: #""revision":4"#))))
    }

    func testPaginationRejectsSnapshotChangesAndReusedIdentifiers() throws {
        var fields = try XCTUnwrap(JSONDecoder().decode(JSONValue.self, from: Data(Self.page.utf8)).objectValue)
        var sample = try XCTUnwrap(fields["items"]?.arrayValue?[1].objectValue)
        fields["total"] = .integer(51)
        fields["items"] = .array((0..<50).map { number in
            var row = sample
            row["id"] = .string("large-\(number)")
            return .object(row)
        })
        let first: SpendingAlertsPage = try JSONValue.object(fields).decode()
        XCTAssertTrue(first.valid())
        var list = SpendingAlertsList(first)
        fields["offset"] = .integer(50)
        sample["id"] = .string("large-1")
        fields["items"] = .array([.object(sample)])
        XCTAssertFalse(try list.append(JSONValue.object(fields).decode()))
        sample["id"] = .string("large-50")
        fields["items"] = .array([.object(sample)])
        fields["snapshot"] = .string("snapshot-2")
        XCTAssertFalse(try list.append(JSONValue.object(fields).decode()))
        XCTAssertEqual(list.items.count, 50)
        fields["snapshot"] = .string(first.snapshot)
        XCTAssertTrue(try list.append(JSONValue.object(fields).decode()))
        XCTAssertEqual(list.items.count, 51)
        XCTAssertFalse(list.hasMore)
    }
}

final class SpendingAlertsStoreTests: LedgerBillTestCase {
    @MainActor func testIgnoreAndSettingsUpdateOnlyTheirOwnEndpointsAndBroadcast() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = SpendingAlertsStore(api: api)
        let scope = api.baseURL.absoluteString + "|fixture"
        let ignored = SpendingAlertsTests.empty.replacingOccurrences(of: #""revision":0"#, with: #""revision":4"#)
        let disabled = ignored.replacingOccurrences(of: #""revision":4"#, with: #""revision":5"#)
            .replacingOccurrences(of: #""enabled":true"#, with: #""enabled":false"#)
        var calls = [String]()
        CoreMockURLProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            calls.append(url.path)
            switch url.path {
            case "/api/v1/spending-alerts":
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(url.query, "month=2026-12&offset=0")
                return try Self.respond(request, SpendingAlertsTests.page)
            case "/api/v1/spending-alerts/ignore":
                XCTAssertEqual(request.httpMethod, "PUT")
                let body = try Self.body(request)
                XCTAssertEqual(body["expectedRevision"], .integer(3))
                XCTAssertEqual(body["expectedUserId"], .string("fixture"))
                XCTAssertEqual(body["alertId"], .string("pair"))
                return try Self.respond(request, ignored)
            case "/api/v1/spending-alerts/settings":
                XCTAssertEqual(request.httpMethod, "PUT")
                let body = try Self.body(request)
                XCTAssertEqual(body["expectedRevision"], .integer(4))
                XCTAssertEqual(body["settings"]["enabled"], .bool(false))
                return try Self.respond(request, disabled)
            default:
                XCTFail("Unexpected ledger request")
                throw URLError(.badURL)
            }
        }
        await store.load(month: "2026-12", scope: scope)
        let page = try XCTUnwrap(store.list?.first)
        let ignore = SpendingAlertWrite(page, .ignore("pair"))
        await store.submit(ignore)
        XCTAssertEqual(api.ledgerRevision, 1)
        XCTAssertEqual(store.list?.items.count, 0)
        await store.submit(ignore)
        XCTAssertNotNil(store.notice)
        let latest = try XCTUnwrap(store.list?.first)
        var settings = latest.settings
        settings.enabled = false
        await store.submit(SpendingAlertWrite(latest, .settings(settings)))
        XCTAssertEqual(api.ledgerRevision, 2)
        XCTAssertEqual(store.list?.first.settings.enabled, false)
        XCTAssertEqual(calls.count, 3)
    }

    @MainActor func testAnOutdatedIgnoreRefreshesAfterConflictWithoutRetrying() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = SpendingAlertsStore(api: api)
        var methods = [String]()
        CoreMockURLProtocol.setHandler { request in
            methods.append(request.httpMethod ?? "")
            if request.httpMethod == "PUT" { return try Self.respond(request, "{}", status: 409) }
            return try Self.respond(request, methods.count == 1 ? SpendingAlertsTests.page : SpendingAlertsTests.empty)
        }
        await store.load(month: nil, scope: api.baseURL.absoluteString + "|fixture")
        let page = try XCTUnwrap(store.list?.first)
        await store.submit(SpendingAlertWrite(page, .ignore("pair")))
        XCTAssertEqual(methods, ["GET", "PUT", "GET"])
        XCTAssertNotNil(store.notice)
        XCTAssertEqual(store.list?.first.total, 0)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testUnknownWriteOutcomeRequiresFreshReadAndNeverRetries() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = SpendingAlertsStore(api: api)
        var methods = [String]()
        CoreMockURLProtocol.setHandler { request in
            methods.append(request.httpMethod ?? "")
            if request.httpMethod == "PUT" { throw URLError(.timedOut) }
            return try Self.respond(request, SpendingAlertsTests.page)
        }
        await store.load(month: nil, scope: api.baseURL.absoluteString + "|fixture")
        let page = try XCTUnwrap(store.list?.first)
        let write = SpendingAlertWrite(page, .ignore("pair"))
        await store.submit(write)
        XCTAssertFalse(store.writable)
        XCTAssertNotNil(store.error)
        await store.submit(write)
        XCTAssertEqual(methods, ["GET", "PUT"])
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testLegacyEndpointWrongAccountAndExpiredSessionCannotDisplayStaleData() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = SpendingAlertsStore(api: api)
        let scope = api.baseURL.absoluteString + "|fixture"
        CoreMockURLProtocol.setHandler { request in try Self.respond(request, "{}", status: 404) }
        await store.load(month: nil, scope: scope)
        XCTAssertTrue(store.error?.contains("升级服务端") == true)
        XCTAssertFalse(store.writable)
        CoreMockURLProtocol.setHandler { request in try Self.respond(request, SpendingAlertsTests.page) }
        await store.load(month: nil, scope: api.baseURL.absoluteString + "|other")
        XCTAssertNil(store.list)
        await store.load(month: nil, scope: scope)
        XCTAssertTrue(store.writable)
        CoreMockURLProtocol.setHandler { request in try Self.respond(request, "{}", status: 401) }
        await store.load(month: nil, scope: scope)
        XCTAssertNil(store.list)
        XCTAssertFalse(store.writable)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
