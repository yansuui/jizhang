import Foundation
import XCTest
@testable import Jizhang

enum SpendingHabitsFixture {
    static let filter = LedgerStatisticsFilter(period: .month("2026-11"), accountID: "cash+card")
    static let at: Int64 = 1_796_486_400_000
    static let start: Int64 = 1_793_462_400_000
    static let zero = #"{"amountCents":0,"count":0,"activeDays":0,"weeklyHundredths":0,"averageCents":null}"#
    static let current = #"{"amountCents":6000,"count":4,"activeDays":4,"weeklyHundredths":93,"averageCents":1500}"#
    static let previous = #"{"amountCents":3000,"count":3,"activeDays":3,"weeklyHundredths":68,"averageCents":1000}"#
    static let delta = #"{"amountCents":3000,"count":1,"weeklyHundredths":25,"averageCents":500}"#

    static func report(empty: Bool = false) -> String {
        func group(_ id: String, _ title: String, populated: Bool) -> String {
            let used = populated && !empty
            return """
            {"id":"\(id)","title":"\(title)","current":\(used ? current : zero),"previous":\(used ? previous : zero),
             "change":\(used ? delta : "null"),"limitation":\(used ? "null" : "\"empty\"")}
            """
        }
        let category = empty ? "" : group("category:food", "餐饮", populated: true)
        let slots = [("night", "凌晨"), ("morning", "上午"), ("afternoon", "下午"),
                     ("evening", "晚间"), ("unknown", "零点")].map {
            group($0.0, $0.1, populated: $0.0 == "afternoon")
        }.joined(separator: ",")
        return """
        {"userId":"fixture","revision":"fixture-revision","accountId":"cash+card",
         "window":{"kind":"month","label":"2026年11月","timeZone":"Asia/Shanghai","from":1793462400000,"to":1796054400000,"calculatedAt":\(at)},
         "previousWindow":{"kind":"month","label":"2026年10月","timeZone":"Asia/Shanghai","from":1790784000000,"to":1793462400000,"calculatedAt":\(at)},
         "current":{"days":30,"complete":true,"futureCount":0,"refundIncomeCents":7000,"netConsumptionCents":\(empty ? -7000 : -1000)},
         "previous":{"days":31,"complete":true,"futureCount":0,"refundIncomeCents":0,"netConsumptionCents":\(empty ? 0 : 3000)},
         "total":\(group("all", "全部支出", populated: true)),"categories":[\(category)],"slots":[\(slots)]}
        """
    }

    static let statistics = """
    {"accountId":"cash+card",
     "window":{"kind":"month","label":"2026年11月","timeZone":"Asia/Shanghai","from":1793462400000,"to":1796054400000,"calculatedAt":\(at)},
     "previousWindow":{"kind":"month","label":"2026年10月","timeZone":"Asia/Shanghai","from":1790784000000,"to":1793462400000,"calculatedAt":\(at)},
     "summary":{"incomeCents":7000,"expenseCents":6000,"refundIncomeCents":7000,"salaryIncomeCents":0,
                "surplusCents":1000,"expenseCount":4,"incomeCount":1,"categorizedIncomeCents":7000},
     "previous":{"incomeCents":0,"expenseCents":3000,"surplusCents":-3000,"refundIncomeCents":0},
     "changes":{"income":{"deltaCents":7000},"expense":{"deltaCents":3000},"surplus":{"deltaCents":4000}},
     "expenseCategories":[{"categoryId":"food","categoryName":"餐饮","amountCents":6000,"ratio":1}],
     "incomeCategories":[{"categoryId":"refund","categoryName":"退款","amountCents":7000,"ratio":1}],
     "trend":{"items":[{"month":"2026-11","monthStart":1793462400000,"incomeCents":7000,
                        "netExpenseCents":6000,"surplusCents":1000}]}}
    """

    static let review = """
    {"userId":"fixture","revision":"fixture-revision","picks":[
     {"groupId":"category:food","focus":"combined","review":"dates"},
     {"groupId":"afternoon","focus":"average","review":"large"}]}
    """

    static func entries() -> String {
        let items = (0..<4).reversed().map { index in
            let date = start + 43_200_000 + Int64(index) * 86_400_000
            return """
            {"id":"bill-\(index)","date":\(date),"accountId":"cash+card","accountName":"日常",
             "categoryId":"food","categoryName":"餐饮","amountCents":1500}
            """
        }.joined(separator: ",")
        return """
        {"userId":"fixture","revision":"fixture-revision","group":"afternoon","side":"current",
         "limit":50,"total":4,"offset":0,"amountCents":6000,"items":[\(items)]}
        """
    }

    static func decode<T: Decodable>(_ value: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(value.utf8))
    }
}

final class LedgerSpendingHabitsTests: XCTestCase {
    private typealias Fixture = SpendingHabitsFixture

    func testComparesTwoBeijingMonthsAndKeepsRefundsSeparate() throws {
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        try report.validate(for: Fixture.filter, anchor: Fixture.at, user: "fixture")
        XCTAssertTrue(report.canAnalyze)
        XCTAssertEqual(report.current.netConsumptionCents, -1000)
        XCTAssertEqual(report.total.current.count, 4)
        XCTAssertEqual(report.total.change?.description(.combined), "每周多 0.25 笔，笔均多 ¥5.00")
        XCTAssertTrue(report.total.current.detail.contains("每周 0.93 笔"))
        let body = try report.confirmation(Fixture.filter)
        XCTAssertEqual(body["at"], .integer(Fixture.at))
        XCTAssertEqual(body["accountId"], .string("cash+card"))
        XCTAssertEqual(body["expectedUserId"], .string("fixture"))
        XCTAssertEqual(body["revision"], .string("fixture-revision"))
        XCTAssertEqual(body["total"], .null)
    }

    func testMatchesTheDisplayedStatisticsByPeriodAccountExpenseRefundAndCategory() throws {
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        let source = try LedgerStatisticsFixture.report(Fixture.statistics).validated(for: Fixture.filter)
        XCTAssertTrue(report.matches(source))
        for (before, after) in [("cash+card", "cash"), ("1790784000000", "1790784000001"),
                                ("expenseCount\":4", "expenseCount\":5"), ("expenseCents\":6000", "expenseCents\":5999"),
                                ("expenseCents\":3000", "expenseCents\":3001"), ("amountCents\":6000", "amountCents\":5000"),
                                ("refundIncomeCents\":7000", "refundIncomeCents\":6999"),
                                ("refundIncomeCents\":0", "refundIncomeCents\":1"), ("food", "other"), ("餐饮", "其他")] {
            let changed = try LedgerStatisticsFixture.report(Fixture.statistics.replacingOccurrences(of: before, with: after))
            XCTAssertFalse(report.matches(changed), before)
        }
    }

    func testRefundOnlyMonthDoesNotInventASelectedChange() throws {
        let empty: LedgerSpendingHabits = try Fixture.decode(Fixture.report(empty: true))
        try empty.validate(for: Fixture.filter, anchor: nil, user: "fixture")
        XCTAssertFalse(empty.canAnalyze)
        XCTAssertEqual(empty.total.limitation, .empty)
        XCTAssertThrowsError(try empty.confirmation(Fixture.filter))
    }

    func testRejectsWrongScopeClockPeriodsAndInconsistentTotals() throws {
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        XCTAssertThrowsError(try report.confirmation(.init(period: .month("2026-10"), accountID: "cash+card")))
        XCTAssertThrowsError(try report.confirmation(.init(period: .month("2026-11"), accountID: "other")))
        XCTAssertThrowsError(try report.validate(for: Fixture.filter, anchor: nil, user: "other"))
        XCTAssertThrowsError(try report.validate(for: Fixture.filter, anchor: Fixture.at + 1, user: "fixture"))
        XCTAssertThrowsError(try report.validate(for: .init(period: .month("2026-11")), anchor: nil, user: "fixture"))
        for (original, invalid) in [("1790784000000", "1790784000001"), ("-1000", "0"),
                                    ("category:food", "night"), ("weeklyHundredths\":93", "weeklyHundredths\":94"),
                                    ("averageCents\":500", "averageCents\":501"), ("days\":30", "days\":29"),
                                    ("activeDays\":4", "activeDays\":1"), ("amountCents\":6000", "amountCents\":9223372036854775807"),
                                    ("afternoon", "morning"), ("futureCount\":0", "futureCount\":1")] {
            let source = Fixture.report().replacingOccurrences(of: original, with: invalid)
            let bad: LedgerSpendingHabits = try Fixture.decode(source)
            XCTAssertThrowsError(try bad.validate(for: Fixture.filter, anchor: nil, user: "fixture"), original)
        }
    }

    func testAIReferencesMustBeComparableUniqueAndCurrent() throws {
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        let result: LedgerHabitReview = try Fixture.decode(Fixture.review)
        try result.validate(report)
        for invalid in ["night", "category:food", "missing"] {
            let value: LedgerHabitReview = try Fixture.decode(Fixture.review.replacingOccurrences(of: "afternoon", with: invalid))
            XCTAssertThrowsError(try value.validate(report))
        }
        let stale: LedgerHabitReview = try Fixture.decode(Fixture.review.replacingOccurrences(of: "fixture-revision", with: "old"))
        XCTAssertThrowsError(try stale.validate(report))
    }

    func testDrilldownRejectsWrongHourAccountSideDuplicatesAndAmounts() throws {
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        let page: LedgerHabitPage = try Fixture.decode(Fixture.entries())
        let group = report.slots[2]
        try page.validate(report: report, selected: group, period: .current, prior: [])
        XCTAssertThrowsError(try page.validate(report: report, selected: group, period: .previous, prior: []))
        for (before, after) in [("bill-1", "bill-2"), ("cash+card", "cash"), ("1500", "1499"),
                                 ("fixture-revision", "old"), ("1793505600000", "1793462400000")] {
            let altered: LedgerHabitPage = try Fixture.decode(Fixture.entries().replacingOccurrences(of: before, with: after))
            XCTAssertThrowsError(try altered.validate(report: report, selected: group, period: .current, prior: []), before)
        }
    }

    func testDrilldownRejectsDifferentSamplesEvenWhenCountAndAmountAreUnchanged() throws {
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        for (before, after) in [("food", "other"), ("餐饮", "其他"), ("1793592000000", "1793505600001")] {
            let page: LedgerHabitPage = try Fixture.decode(Fixture.entries().replacingOccurrences(of: before, with: after))
            XCTAssertThrowsError(try page.validate(report: report, selected: report.slots[2], period: .current, prior: []), before)
        }
    }

    func testNextPageMustContinueTheSameStableOrderAndFinishAtTheVerifiedTotal() throws {
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        let page: LedgerHabitPage = try Fixture.decode(Fixture.entries())
        let first = page.items[0]
        func check(_ items: [LedgerHabitPage.Item], offset: Int = 1) throws {
            let next = LedgerHabitPage(userId: report.userId, revision: report.revision, group: "all",
                                       side: .current, total: 4, amountCents: 6000, offset: offset, limit: 50, items: items)
            try next.validate(report: report, selected: report.total, period: .current, prior: [first])
        }
        let rest = Array(page.items.dropFirst())
        try check(rest)
        XCTAssertThrowsError(try check(rest, offset: 2))
        XCTAssertThrowsError(try check([first] + Array(rest.dropFirst())))
        XCTAssertThrowsError(try check(rest.reversed()))
        XCTAssertThrowsError(try check(Array(rest.dropLast())))
    }

    func testMidnightIsAmbiguousAndOneMillisecondLaterIsNight() {
        func item(_ offset: Int64) -> LedgerHabitPage.Item {
            LedgerHabitPage.Item(id: "fixture", date: Fixture.start + offset, accountId: "cash", accountName: "现金",
                                 categoryId: "food", categoryName: "餐饮", amountCents: 1)
        }
        XCTAssertTrue(item(0).belongs(to: "unknown"))
        XCTAssertFalse(item(0).belongs(to: "night"))
        XCTAssertTrue(item(1).belongs(to: "night"))
        XCTAssertTrue(item(21_600_000).belongs(to: "morning"))
        XCTAssertTrue(item(43_200_000).belongs(to: "afternoon"))
        XCTAssertTrue(item(64_800_000).belongs(to: "evening"))
        XCTAssertTrue(item(0).belongs(to: "category:food"))
    }
}

final class LedgerSpendingHabitsStoreTests: LedgerBillTestCase {
    private typealias Fixture = SpendingHabitsFixture

    @MainActor func testOnlyExplicitSelectionContactsAIAndUnderlyingBillsAreReadOnly() async throws {
        let api = try api()
        defer { api.invalidate() }
        let scope = api.baseURL.absoluteString + "|fixture"
        let store = LedgerSpendingHabitsStore(api: api)
        let details = LedgerHabitEntriesStore()
        var calls: [String] = []
        CoreMockURLProtocol.setHandler { request in
            let url = try XCTUnwrap(request.url)
            calls.append(url.path)
            if url.path == "/api/v1/ai/spending-habits" {
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try Self.body(request)
                XCTAssertEqual(body["expectedUserId"], .string("fixture"))
                XCTAssertEqual(body["at"], .integer(Fixture.at))
                XCTAssertEqual(body["month"], .string("2026-11"))
                return try Self.respond(request, Fixture.review)
            }
            XCTAssertEqual(request.httpMethod, "GET")
            if url.path.hasSuffix("/entries") {
                XCTAssertTrue(url.query?.contains("group=afternoon&side=current&offset=0") == true)
                return try Self.respond(request, Fixture.entries())
            }
            XCTAssertEqual(url.query, "kind=month&month=2026-11&accountId=cash%2Bcard&at=1796486400000")
            return try Self.respond(request, Fixture.report())
        }
        let source = try LedgerStatisticsFixture.report(Fixture.statistics).validated(for: Fixture.filter)
        await store.load(filter: Fixture.filter, source: source, scope: scope)
        let report = try XCTUnwrap(store.visible(scope: scope))
        await store.analyze(scope: scope, confirmedRevision: "old")
        await store.analyze(scope: scope + "-different", confirmedRevision: report.revision)
        XCTAssertEqual(calls.count, 1)
        await store.analyze(scope: scope, confirmedRevision: report.revision)
        XCTAssertEqual(store.review?.picks.count, 2)
        await details.load(api: api, filter: Fixture.filter, report: report, group: report.slots[2], period: .current)
        XCTAssertEqual(details.items.count, 4)
        XCTAssertEqual(calls, ["/api/v1/stats/spending-habits", "/api/v1/ai/spending-habits", "/api/v1/stats/spending-habits/entries"])
        XCTAssertEqual(api.ledgerRevision, 0)
        api.notifyLedgerChanged()
        XCTAssertNil(store.visible(scope: scope))
        store.reset()
        XCTAssertNil(store.review)
        XCTAssertNil(store.report)
    }

    @MainActor func testDifferentStatisticsRequireFreshReadBeforeAISelection() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerSpendingHabitsStore(api: api)
        let scope = api.baseURL.absoluteString + "|fixture"
        let source = try LedgerStatisticsFixture.report(Fixture.statistics.replacingOccurrences(of: "food", with: "other"))
        var calls = 0
        CoreMockURLProtocol.setHandler { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.query?.contains("&at="), calls == 1)
            return try Self.respond(request, Fixture.report())
        }
        await store.load(filter: Fixture.filter, source: source, scope: scope)
        XCTAssertNil(store.visible(scope: scope))
        XCTAssertTrue(store.error?.contains("收支统计") == true)
        await store.analyze(scope: scope, confirmedRevision: "fixture-revision")
        XCTAssertEqual(calls, 1)
        await store.load(filter: Fixture.filter, source: nil, scope: scope)
        XCTAssertNotNil(store.visible(scope: scope))
        XCTAssertNil(store.error)
        XCTAssertEqual(calls, 2)
    }

    @MainActor func testUnavailableAIKeepsVerifiedFactsAndConflictClearsStaleData() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerSpendingHabitsStore(api: api)
        let scope = api.baseURL.absoluteString + "|fixture"
        var posts = 0
        CoreMockURLProtocol.setHandler { request in
            if request.httpMethod == "GET" { return try Self.respond(request, Fixture.report()) }
            posts += 1
            return try Self.respond(request, "{}", status: posts == 1 ? 502 : 409)
        }
        await store.load(filter: Fixture.filter, source: nil, scope: scope)
        await store.analyze(scope: scope, confirmedRevision: "fixture-revision")
        XCTAssertNotNil(store.visible(scope: scope))
        XCTAssertNotNil(store.reviewError)
        XCTAssertNil(store.review)
        await store.analyze(scope: scope, confirmedRevision: "fixture-revision")
        XCTAssertNil(store.visible(scope: scope))
        XCTAssertNotNil(store.error)
        XCTAssertEqual(posts, 2)
    }

    @MainActor func testDetailConflictDropsOldPageAndCannotAutomaticallyRequestAnalysis() async throws {
        let api = try api()
        defer { api.invalidate() }
        let report: LedgerSpendingHabits = try Fixture.decode(Fixture.report())
        let details = LedgerHabitEntriesStore()
        var calls = 0
        CoreMockURLProtocol.setHandler { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "GET")
            if calls == 1 { return try Self.respond(request, Fixture.entries()) }
            return try Self.respond(request, "{}", status: 409)
        }
        await details.load(api: api, filter: Fixture.filter, report: report, group: report.slots[2], period: .current)
        XCTAssertEqual(details.items.count, 4)
        await details.load(api: api, filter: Fixture.filter, report: report, group: report.slots[2], period: .previous)
        XCTAssertTrue(details.items.isEmpty)
        XCTAssertTrue(details.error?.contains("返回消费习惯") == true)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testOldServerOfflineAndUnrelatedScopeNeverShowAPreviousReport() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerSpendingHabitsStore(api: api)
        let scope = api.baseURL.absoluteString + "|fixture"
        var reads = 0
        CoreMockURLProtocol.setHandler { request in
            reads += 1
            if reads == 1 { return try Self.respond(request, "{}", status: 404) }
            if reads == 4 { throw URLError(.notConnectedToInternet) }
            return try Self.respond(request, Fixture.report())
        }
        await store.load(filter: Fixture.filter, source: nil, scope: scope)
        XCTAssertTrue(store.error?.contains("升级服务端") == true)
        await store.load(filter: Fixture.filter, source: nil, scope: scope + "-different")
        XCTAssertNil(store.report)
        await store.load(filter: Fixture.filter, source: nil, scope: scope)
        XCTAssertNotNil(store.report)
        await store.load(filter: Fixture.filter, source: nil, scope: scope)
        XCTAssertNil(store.report)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension LedgerSpendingHabitsStoreTests {
    @MainActor func testSpendingHabitsAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for (name, hidden, dark, empty) in [
            ("habits-375", false, false, false), ("habits-large-dark", false, true, false),
            ("habits-private", true, true, false), ("habits-empty", false, false, true)
        ] {
            privacy.isBalanceHidden = hidden
            let ready = hidden ? nil : expectation(description: name)
            CoreMockURLProtocol.setHandler { request in
                XCTAssertFalse(hidden)
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/stats/spending-habits")
                ready?.fulfill()
                return try Self.respond(request, Fixture.report(empty: empty))
            }
            try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                            captureBottom: dark && !hidden) {
                LedgerSpendingHabitsView(api: api, filter: Fixture.filter, source: nil, accountName: "日常")
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
                    .environment(\.jizhangAccountScope, api.baseURL.absoluteString + "|fixture")
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
#endif
