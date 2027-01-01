import Foundation
import XCTest
@testable import Jizhang

private enum SuggestionFixture {
    static let full = """
    {"userId":"fixture","asOfDay":"2026-11-15","month":"2026-11","revision":"example-placeholder","budgetRevision":1,
    "totalCents":50000,"payDay":15,"categories":[{"categoryId":"food","name":"餐饮","limitCents":16000}],
    "categoryTotalCents":16000,"usedCents":8250,"fixedCents":12250,"floorCents":16000,
    "history":[{"month":"2026-08","expenseCents":20000,"incomeExcludingRefundsCents":40000},
    {"month":"2026-09","expenseCents":25000,"incomeExcludingRefundsCents":40000},
    {"month":"2026-10","expenseCents":45000,"incomeExcludingRefundsCents":40000}],
    "fixed":{"actualCents":3250,"pendingCents":5000,"ungeneratedCents":4000,"reviewCount":0},
    "goal":{"dueDay":"2026-12-31","gapCents":24001,"overdue":false,"months":2,"monthlyCents":12001},
    "averageIncomeCents":40000,"goalCapCents":27999,
    "options":[{"choice":"mean","referenceCents":30000,"totalCents":27999},
    {"choice":"median","referenceCents":25000,"totalCents":25000}]}
    """
    static let pick = """
    {"userId":"fixture","revision":"example-placeholder","choice":"median","focus":"savings"}
    """
    static var empty: String {
        let prefix = full.components(separatedBy: #""options":"#)[0]
        return prefix.replacingOccurrences(of: "45000", with: "0") + #""options":[]}"#
    }

    static func decode(_ json: String = full) throws -> BudgetSuggestionBook {
        try JSONDecoder().decode(BudgetSuggestionBook.self, from: Data(json.utf8))
    }

    static func json(_ body: JSONValue) throws -> String {
        String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
    }
}

final class BudgetSuggestionTests: XCTestCase {
    private typealias F = SuggestionFixture

    func testVerifiesMonthsCentsGoalAndUnchangedCategoryLimits() throws {
        let value = try F.decode()
        XCTAssertTrue(value.valid)
        XCTAssertTrue(try F.decode(F.empty).valid)
        for (old, new) in [
            ("2026-11-15", "2026-10-15"), ("2026-12-31", "2026-11-14"),
            ("2026-09", "2026-08"), ("12250", "13000"), ("12001", "12000"), ("27999", "28000"),
            ("5000,", "5001,"), ("30000", "30001"), ("45000", "9007199254740992"),
            (#""categoryTotalCents":16000"#, #""categoryTotalCents":15000"#),
            (#""months":2"#, #""months":1"#), (#""payDay":15"#, #""payDay":32"#)
        ] {
            let page = try F.decode(F.full.replacingOccurrences(of: old, with: new))
            XCTAssertFalse(page.valid, old)
            XCTAssertNil(page.write(for: page.options[0]))
        }
    }

    func testNoOpDoesNotOfferToSaveAndAISelectionMustMatchTheSameVersion() throws {
        let page = try F.decode(F.full.replacingOccurrences(of: "50000", with: "27999"))
        XCTAssertTrue(page.valid)
        XCTAssertNil(page.write(for: page.options[0]))
        let good = try JSONDecoder().decode(BudgetRecommendation.self, from: Data(F.pick.utf8))
        XCTAssertNotNil(good.reason(in: page))
        for key in ["fixture", "example-placeholder", "savings"] {
            let pick = try JSONDecoder().decode(BudgetRecommendation.self,
                from: Data(F.pick.replacingOccurrences(of: key, with: "other").utf8))
            XCTAssertNil(pick.reason(in: page))
        }
    }

    func testReceiptMustEchoOriginalRequestAndNextRevision() throws {
        let page = try F.decode()
        let write = try XCTUnwrap(page.write(for: page.options[0]))
        let saved = JSONValue.object(["request": write.body, "revision": .integer(2)])
        XCTAssertTrue(write.matches(saved))
        XCTAssertFalse(write.matches(.object(["request": write.body, "revision": .integer(3)])))
        let other = try XCTUnwrap(page.write(for: page.options[1]))
        XCTAssertFalse(other.matches(saved))
        XCTAssertEqual(write.body["categoryTotalCents"], .integer(16000))
        XCTAssertEqual(write.body["totalCents"], .integer(27999))
    }
}

final class BudgetSuggestionStoreTests: LedgerBillTestCase {
    private typealias F = SuggestionFixture
    private typealias Store = LedgerOnlineStore<BudgetSuggestionBook>

    @MainActor func testOpeningAndCancellingAProposalDoesNotSendOrSave() async throws {
        let client = try api()
        defer { client.invalidate() }
        let store = Store(api: client)
        var methods: [String] = []
        CoreMockURLProtocol.setHandler { request in
            methods.append(request.httpMethod ?? "")
            XCTAssertEqual(request.url?.path, "/api/v1/budget/suggestions")
            return try Self.respond(request, F.full)
        }
        await store.load()
        let page = try XCTUnwrap(store.book)
        XCTAssertNotNil(page.write(for: page.options[1]))
        await BudgetRecommendationStore().request(page, api: client, confirmedRevision: "old")
        XCTAssertEqual(methods, ["GET"])
        XCTAssertNil(store.pending)
        XCTAssertNil(try client.offlineBills?.onlineCheckpoint(BudgetSuggestionWrite.self, api: client, for: "fixture"))
        XCTAssertEqual(client.ledgerRevision, 0)
    }

    @MainActor func testAIReadsOnlyAfterConfirmationAndRejectsStaleResponses() async throws {
        let client = try api()
        defer { client.invalidate() }
        let ai = BudgetRecommendationStore()
        let page = try F.decode()
        var calls = 0
        CoreMockURLProtocol.setHandler { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/budget-suggestions")
            XCTAssertEqual(try Self.body(request), page.confirmation)
            if calls == 2 { throw URLError(.notConnectedToInternet) }
            return try Self.respond(request, F.pick, status: calls == 1 ? 200 : 409)
        }
        await ai.request(page, api: client, confirmedRevision: page.revision)
        XCTAssertEqual(ai.result?.choice, .median)
        await ai.request(page, api: client, confirmedRevision: page.revision)
        XCTAssertNil(ai.result)
        XCTAssertFalse(ai.stale)
        XCTAssertNotNil(ai.message)
        await ai.request(page, api: client, confirmedRevision: page.revision)
        XCTAssertTrue(ai.stale)
        XCTAssertNil(ai.result)
        XCTAssertEqual(client.ledgerRevision, 0)
    }

    @MainActor func testDisappearingWhileAIIsRunningDoesNotPublishLateRecommendation() async throws {
        let client = try api()
        defer { client.invalidate() }
        let ai = BudgetRecommendationStore()
        let page = try F.decode()
        let started = expectation(description: "已发送汇总")
        let release = DispatchSemaphore(value: 0)
        CoreMockURLProtocol.setHandler { request in
            started.fulfill()
            guard release.wait(timeout: .now() + 3) == .success else { throw URLError(.timedOut) }
            return try Self.respond(request, F.pick)
        }
        let task = Task { await ai.request(page, api: client, confirmedRevision: page.revision) }
        await fulfillment(of: [started], timeout: 2)
        ai.clear()
        release.signal()
        await task.value
        XCTAssertNil(ai.result)
        XCTAssertFalse(ai.busy)
    }

    @MainActor func testChangedBudgetClearsRejectedCheckpointAndRequiresNewReview() async throws {
        let client = try api()
        defer { client.invalidate() }
        let store = Store(api: client)
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, F.full) }
            return try Self.respond(request, #"{"error":{"code":"CONFLICT","message":"fixture"}}"#, status: 409)
        }
        await store.load()
        let page = try XCTUnwrap(store.book)
        await store.confirm(try XCTUnwrap(page.write(for: page.options[1])))
        XCTAssertNil(store.pending)
        XCTAssertFalse(store.writable)
        XCTAssertTrue(store.notice?.contains("未保存") == true)
        XCTAssertEqual(client.ledgerRevision, 0)
    }

    @MainActor func testLostResponseRestoresOnlyOriginalReceiptOnRestart() async throws {
        let client = try api()
        let store = Store(api: client)
        var puts = 0
        var reads = 0
        var saved: JSONValue?
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "PUT" {
                puts += 1
                let body = try Self.body(request)
                saved = .object(["operationId": body["operationId"], "method": .string("PUT"),
                    "resource": .string("/api/v1/budget/suggestions"), "statusCode": .integer(200),
                    "response": .object(["request": body, "revision": .integer(2)])])
                throw URLError(.timedOut)
            }
            if request.url?.path.contains("/operations/") == true {
                reads += 1
                if reads == 1 { throw URLError(.notConnectedToInternet) }
                return try Self.respond(request, F.json(XCTUnwrap(saved)))
            }
            return try Self.respond(request, F.full)
        }
        await store.load()
        let page = try XCTUnwrap(store.book)
        let write = try XCTUnwrap(page.write(for: page.options[0]))
        await store.confirm(write)
        XCTAssertEqual(store.pending, write)
        client.invalidate()
        let next = try api()
        defer { next.invalidate() }
        let restarted = Store(api: next)
        await restarted.load()
        XCTAssertNil(restarted.pending)
        XCTAssertEqual(next.ledgerRevision, 1)
        XCTAssertEqual(puts, 1)
        XCTAssertEqual(reads, 2)
    }

    @MainActor func testWrongAccountAndOldServerNeverEnableConfirmation() async throws {
        let client = try api(user: "other")
        defer { client.invalidate() }
        let store = Store(api: client)
        CoreMockURLProtocol.setHandler { try Self.respond($0, F.full) }
        await store.load()
        XCTAssertNil(store.book)
        XCTAssertFalse(store.writable)
        CoreMockURLProtocol.setHandler { try Self.respond($0, "{}", status: 404) }
        await store.load()
        XCTAssertTrue(store.notice?.contains("升级") == true)
        XCTAssertFalse(store.writable)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension BudgetSuggestionStoreTests {
    @MainActor func testBudgetSuggestionsAt375PointsWithPrivacyAndLargeText() async throws {
        let client = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; client.invalidate() }
        for (name, hidden, dark, empty) in [
            ("budget-suggestions", false, false, false), ("budget-suggestions-dark", false, true, false),
            ("budget-suggestions-private", true, true, false), ("budget-suggestions-empty", false, false, true)
        ] {
            privacy.isBalanceHidden = hidden
            let ready = hidden ? nil : expectation(description: name)
            CoreMockURLProtocol.setHandler { request in
                XCTAssertFalse(hidden)
                XCTAssertEqual(request.httpMethod, "GET")
                ready?.fulfill()
                return try Self.respond(request, empty ? F.empty : F.full)
            }
            try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                            captureBottom: dark && !hidden) {
                BudgetSuggestionsView(api: client)
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
                    .environment(\.scenePhase, .active)
            }
        }
        XCTAssertEqual(client.ledgerRevision, 0)
    }
}
#endif
