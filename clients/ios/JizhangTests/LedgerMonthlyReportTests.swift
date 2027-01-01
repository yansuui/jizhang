import Foundation
import XCTest
@testable import Jizhang

private enum MonthlyReportFixture {
    static let full = """
    {"userId":"fixture","revision":"fixture-version","comparable":true,"month":"2026-11","accountId":null,"phase":"closed",
     "window":{"kind":"month","label":"2026年11月","timeZone":"Asia/Shanghai","from":1793462400000,"to":1796054400000,"calculatedAt":1796486400000},
     "previousWindow":{"kind":"month","label":"2026年10月","timeZone":"Asia/Shanghai","from":1790784000000,"to":1793462400000,"calculatedAt":1796486400000},
     "summary":{"incomeCents":803000,"expenseCents":10000,"surplusCents":793000,"salaryIncomeCents":800000,"refundIncomeCents":3000,
        "categorizedIncomeCents":3000,"incomeCount":1,"expenseCount":2,"ordinaryIncomeCents":0,"incomeExcludingRefundsCents":800000,"netConsumptionCents":7000},
     "previous":{"incomeCents":0,"expenseCents":2000,"surplusCents":-2000,"refundIncomeCents":0},
     "changes":{"income":{"deltaCents":803000},"expense":{"deltaCents":8000},"surplus":{"deltaCents":795000}},
     "activeDays":3,"peakDay":{"day":"2026-11-01","expenseCents":6000},
     "budget":{"revision":1,"limitCents":9000,"usedCents":10000,"remainingCents":-1000,
        "categories":[{"categoryId":"food","name":"餐饮","limitCents":5000,"usedCents":6000,"remainingCents":-1000}]},
     "categoryChanges":[{"categoryId":"food","categoryName":"餐饮","previousCents":2000,"amountCents":6000,"deltaCents":4000},
        {"categoryId":"transport","categoryName":"交通","previousCents":0,"amountCents":4000,"deltaCents":4000}]}
    """
    static let empty = """
    {"userId":"fixture","revision":"fixture-empty","comparable":false,"month":"2026-11","phase":"closed",
     "window":{"kind":"month","label":"2026年11月","timeZone":"Asia/Shanghai","from":1793462400000,"to":1796054400000,"calculatedAt":1796486400000},
     "previousWindow":{"kind":"month","label":"2026年10月","timeZone":"Asia/Shanghai","from":1790784000000,"to":1793462400000,"calculatedAt":1796486400000},
     "summary":{"incomeCents":0,"expenseCents":0,"surplusCents":0,"salaryIncomeCents":0,"refundIncomeCents":0,"categorizedIncomeCents":0,
       "incomeCount":0,"expenseCount":0,"ordinaryIncomeCents":0,"incomeExcludingRefundsCents":0,"netConsumptionCents":0},
     "previous":{"incomeCents":0,"expenseCents":0,"surplusCents":0,"refundIncomeCents":0},
     "changes":{"income":{"deltaCents":0},"expense":{"deltaCents":0},"surplus":{"deltaCents":0}},
     "activeDays":0,"peakDay":null,"budget":null,"categoryChanges":[]}
    """
    static let review = #"{"userId":"fixture","revision":"fixture-version","picks":["budget","category0","refund"]}"#

    static func report(_ json: String = full) throws -> LedgerMonthlyReport {
        try JSONDecoder().decode(LedgerMonthlyReport.self, from: Data(json.utf8))
    }
}

final class LedgerMonthlyReportTests: XCTestCase {
    private typealias F = MonthlyReportFixture

    func testGrossBudgetRefundsAndHighlightsAreVerifiable() throws {
        let value = try F.report()
        try value.validate(month: "2026-11", account: nil, user: "fixture")
        XCTAssertEqual(value.summary.breakdown?.netConsumptionCents, 7000)
        XCTAssertEqual(value.budget?.remainingCents, -1000)
        XCTAssertEqual(value.highlights["budget"], "月预算超出 ¥10.00")
        XCTAssertEqual(value.highlights["category0"], "餐饮支出 ¥60.00，比上月增加 ¥40.00")
        XCTAssertEqual(value.confirmation["expectedUserId"], .string("fixture"))
        XCTAssertEqual(value.confirmation["summary"], .null)
    }

    func testEmptyMonthAndAccountHaveNoGlobalLimits() throws {
        let empty = try F.report(F.empty)
        try empty.validate(month: "2026-11", account: nil, user: "fixture")
        XCTAssertFalse(empty.canReview)
        XCTAssertNil(empty.highlights["budget"])
        let scoped = try F.report(F.empty.replacingOccurrences(of: #""budget":null"#, with: #""accountId":"cash+card""#))
        try scoped.validate(month: "2026-11", account: "cash+card", user: "fixture")
        XCTAssertEqual(scoped.confirmation["accountId"], .string("cash+card"))
        let invalid = try F.report(F.full.replacingOccurrences(of: #""accountId":null"#, with: #""accountId":"cash+card""#))
        XCTAssertThrowsError(try invalid.validate(month: "2026-11", account: "cash+card", user: "fixture"))
    }

    func testRejectsMixedMonthsScopesAmountsAndStaleLimits() throws {
        let value = try F.report()
        XCTAssertThrowsError(try value.validate(month: "2026-10", account: nil, user: "fixture"))
        XCTAssertThrowsError(try value.validate(month: "2026-11", account: nil, user: "other"))
        for (key, bad) in [("1790784000000","1790784000001"), ("closed","open"), ("2026-11-01","2026-11-31"),
                           ("-1000","-1001"), ("795000","795001"), ("7000","-1"), ("\"deltaCents\":4000","\"deltaCents\":5000"),
                           ("\"usedCents\":10000","\"usedCents\":7000"), ("793000","9223372036854775807")] {
            let invalid = try F.report(F.full.replacingOccurrences(of: key, with: bad))
            XCTAssertThrowsError(try invalid.validate(month: "2026-11", account: nil, user: "fixture"), key)
        }
    }

    func testOpenMonthOmitsFullMonthDeltasAndRejectsInventedSelections() throws {
        let partial = try XCTUnwrap(F.full.range(of: #""categoryChanges":"#))
        let open = try F.report((String(F.full[..<partial.upperBound]) + "[]}")
            .replacingOccurrences(of: "closed", with: "open").replacingOccurrences(of: "true", with: "false")
            .replacingOccurrences(of: "1796486400000", with: "1793462400010"))
        try open.validate(month: "2026-11", account: nil, user: "fixture")
        XCTAssertNil(open.highlights["category0"])
        XCTAssertEqual(open.highlights["expense"], "支出 ¥100.00")
        let closed = try F.report()
        for (key, bad) in [("fixture-version","old"), ("category0","category3"), ("refund","budget"), ("budget","任意解读")] {
            let response = F.review.replacingOccurrences(of: key, with: bad)
            let result = try JSONDecoder().decode(LedgerMonthlyReview.self, from: Data(response.utf8))
            XCTAssertThrowsError(try result.descriptions(for: closed))
        }
    }
}

final class LedgerMonthlyReportStoreTests: LedgerBillTestCase {
    private typealias F = MonthlyReportFixture

    @MainActor func testReadsWithoutAIAndOnlyReviewsConfirmedScopeAndVersion() async throws {
        let api = try api()
        defer { api.invalidate() }
        let scope = api.baseURL.absoluteString + "|fixture"
        let store = LedgerMonthlyReportStore(api: api)
        var calls: [String] = []
        CoreMockURLProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            calls.append(url.path)
            if request.httpMethod == "GET" {
                XCTAssertEqual(url.query, "month=2026-11")
                return try Self.respond(request, F.full)
            }
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try Self.body(request)
            XCTAssertEqual(body["revision"], .string("fixture-version"))
            XCTAssertEqual(body["month"], .string("2026-11"))
            XCTAssertEqual(body["expectedUserId"], .string("fixture"))
            return try Self.respond(request, F.review)
        }
        await store.load(month: "2026-11", account: nil, scope: scope)
        let value = try XCTUnwrap(store.visible(month: "2026-11", account: nil, scope: scope))
        XCTAssertNil(store.visible(month: "2026-10", account: nil, scope: scope))
        XCTAssertNil(store.visible(month: "2026-11", account: "cash", scope: scope))
        await store.review(month: value.month, account: nil, scope: scope + "-other", confirmedRevision: value.revision)
        await store.review(month: value.month, account: nil, scope: scope, confirmedRevision: "old")
        XCTAssertEqual(calls, ["/api/v1/stats/monthly-report"])
        await store.review(month: value.month, account: nil, scope: scope, confirmedRevision: value.revision)
        XCTAssertEqual(store.highlights.first, "月预算超出 ¥10.00")
        XCTAssertEqual(calls, ["/api/v1/stats/monthly-report", "/api/v1/ai/monthly-report"])
        XCTAssertEqual(api.ledgerRevision, 0)
        api.notifyLedgerChanged()
        XCTAssertNil(store.visible(month: value.month, account: nil, scope: scope))
        store.reset()
        XCTAssertTrue(store.highlights.isEmpty)
    }

    @MainActor func testNoProviderKeepsReportConflictRequiresReloadAndRefreshDoesNotReplay() async throws {
        let api = try api()
        defer { api.invalidate() }
        let scope = api.baseURL.absoluteString + "|fixture"
        let store = LedgerMonthlyReportStore(api: api)
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, F.full) }
            posts += 1
            return try Self.respond(request, "{}", status: posts == 1 ? 503 : 409)
        }
        await store.load(month: "2026-11", account: nil, scope: scope)
        await store.review(month: "2026-11", account: nil, scope: scope, confirmedRevision: "fixture-version")
        XCTAssertNotNil(store.reviewError)
        XCTAssertNotNil(store.visible(month: "2026-11", account: nil, scope: scope))
        await store.review(month: "2026-11", account: nil, scope: scope, confirmedRevision: "fixture-version")
        XCTAssertNil(store.visible(month: "2026-11", account: nil, scope: scope))
        XCTAssertNotNil(store.error)
        await store.load(month: "2026-11", account: nil, scope: scope)
        XCTAssertNil(store.error)
        XCTAssertEqual(posts, 2)
    }

    @MainActor func testLateResponseAfterScopeResetIsDiscarded() async throws {
        let api = try api()
        defer { api.invalidate() }
        let scope = api.baseURL.absoluteString + "|fixture"
        let store = LedgerMonthlyReportStore(api: api)
        let started = expectation(description: "选读已发出")
        let release = DispatchSemaphore(value: 0)
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, F.full) }
            started.fulfill()
            guard release.wait(timeout: .now() + 3) == .success else { throw URLError(.timedOut) }
            return try Self.respond(request, F.review)
        }
        await store.load(month: "2026-11", account: nil, scope: scope)
        let pending = Task {
            await store.review(month: "2026-11", account: nil, scope: scope, confirmedRevision: "fixture-version")
        }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(store.reviewing)
        store.reset()
        release.signal()
        await pending.value
        XCTAssertTrue(store.highlights.isEmpty)
        XCTAssertNil(store.reviewError)
        XCTAssertFalse(store.reviewing)
        XCTAssertNil(store.visible(month: "2026-11", account: nil, scope: scope))
    }

    @MainActor func testEmptyMonthAndOldServerNeverStartAI() async throws {
        let api = try api()
        defer { api.invalidate() }
        let scope = api.baseURL.absoluteString + "|fixture"
        let store = LedgerMonthlyReportStore(api: api)
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url?.query == "month=2026-11" { return try Self.respond(request, F.empty) }
            return try Self.respond(request, "{}", status: 404)
        }
        await store.load(month: "2026-11", account: nil, scope: scope)
        await store.review(month: "2026-11", account: nil, scope: scope, confirmedRevision: "fixture-empty")
        XCTAssertNil(store.reviewError)
        await store.load(month: "2026-10", account: nil, scope: scope)
        XCTAssertTrue(store.error?.contains("升级") == true)
        XCTAssertNil(store.visible(month: "2026-11", account: nil, scope: scope))
    }
}
#if canImport(SwiftUI)
import SwiftUI

extension LedgerMonthlyReportStoreTests {
    @MainActor func testMonthlyReportAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for (name, hidden, dark, empty) in [
            ("monthly-375", false, false, false), ("monthly-large-dark", false, true, false),
            ("monthly-private", true, true, false), ("monthly-empty", false, false, true)
        ] {
            privacy.isBalanceHidden = hidden
            let ready = hidden ? nil : expectation(description: name)
            CoreMockURLProtocol.setHandler { request in
                XCTAssertFalse(hidden)
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/stats/monthly-report")
                ready?.fulfill()
                return try Self.respond(request, empty ? F.empty : F.full)
            }
            try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                            captureBottom: dark && !hidden) {
                LedgerMonthlyReportView(api: api, month: "2026-11", account: nil, accountName: nil)
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
                    .environment(\.jizhangAccountScope, api.baseURL.absoluteString + "|fixture")
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
#endif
