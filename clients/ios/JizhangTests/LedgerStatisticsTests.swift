import Foundation
import XCTest
@testable import Jizhang

enum LedgerStatisticsFixture {
    // Synthetic September report with an independent salary and a categorized refund.
    static let json = """
    {
      "accountId":null,
      "window":{"kind":"month","from":1788192000000,"to":1790784000000,"label":"2026年9月","timeZone":"Asia/Shanghai","calculatedAt":1789876800000},
      "previousWindow":{"kind":"month","from":1785513600000,"to":1788192000000,"label":"2026年8月","timeZone":"Asia/Shanghai","calculatedAt":1789876800000},
      "summary":{"incomeCents":995000,"expenseCents":15500,"refundIncomeCents":3000,"salaryIncomeCents":980000,"surplusCents":979500,"expenseCount":2,"incomeCount":2,"categorizedIncomeCents":15000},
      "previous":{"incomeCents":29300,"expenseCents":21900,"surplusCents":7400},
      "changes":{"income":{"deltaCents":965700,"rate":32.95904436860068},"expense":{"deltaCents":-6400,"rate":-0.2922374429223744},"surplus":{"deltaCents":972100,"rate":131.36486486486487}},
      "expenseCategories":[
        {"categoryId":"food","categoryName":"餐饮","amountCents":12500,"ratio":0.8064516129032258},
        {"categoryId":"transport","categoryName":"交通","amountCents":3000,"ratio":0.1935483870967742}
      ],
      "incomeCategories":[
        {"categoryId":"bonus","categoryName":"奖金","amountCents":12000,"ratio":0.8},
        {"categoryId":"refund","categoryName":"退款","amountCents":3000,"ratio":0.2}
      ],
      "trend":{"truncated":false,"items":[
        {"month":"2026-08","monthStart":1785513600000,"incomeCents":29300,"netExpenseCents":21900,"salaryIncomeCents":0,"refundIncomeCents":0,"surplusCents":7400},
        {"month":"2026-09","monthStart":1788192000000,"incomeCents":995000,"netExpenseCents":15500,"salaryIncomeCents":980000,"refundIncomeCents":3000,"surplusCents":979500}
      ]}
    }
    """

    static func report(_ source: String = json) throws -> LedgerStatisticsReport {
        try JSONDecoder().decode(LedgerStatisticsReport.self, from: Data(source.utf8))
    }
}

final class LedgerStatisticsTests: XCTestCase {
    func testReportAndDrilldownUseAccountAndExactPeriod() throws {
        let json = LedgerStatisticsFixture.json.replacingOccurrences(of: "\"accountId\":null", with: "\"accountId\":\"a+b &\"")
        let filter = LedgerStatisticsFilter(period: .month("2026-09"), accountID: "a+b &")
        let report = try LedgerStatisticsFixture.report(json).validated(for: filter)
        XCTAssertTrue(filter.path.contains("accountId=a%2Bb%20%26"))
        XCTAssertEqual(report.summary.incomeCents, 995_000)
        XCTAssertEqual(report.summary.categorizedIncomeCents, 15_000)
        XCTAssertEqual(report.summary.surplusCents, 979_500)
        XCTAssertEqual(report.incomeCategories.map(\.ratio), [0.8, 0.2])
        let query = report.billQuery(categoryID: "refund", kind: .income)
        XCTAssertEqual(query, LedgerBillQuery(type: 1, accountId: filter.accountID, categoryId: "refund",
                                              from: report.window.from, to: report.window.to))
        XCTAssertTrue(query.path().contains("accountId=a%2Bb%20%26"))
        XCTAssertThrowsError(try report.validated(for: LedgerStatisticsFilter()))
    }

    func testChartSelectionChangesPeriodWithoutLosingAccount() throws {
        let points = try LedgerStatisticsFixture.report().trend.items
        for initial in [LedgerStatisticsPeriod.year(2026), .last30, .custom(start: "2026-08-05", end: "2026-09-02"), .month(nil)] {
            var filter = LedgerStatisticsFilter(period: initial, accountID: "cash")
            filter.selectMonth("2026-08", in: points)
            filter.selectMonth(nil, in: points)
            filter.selectMonth("2026-12", in: points)
            XCTAssertEqual(filter.path, "/stats/report?kind=month&month=2026-08&accountId=cash")
            XCTAssertEqual(filter.highlighted(in: points)?.month, "2026-08")
        }
    }

    func testDatePickerUsesBothBeijingDatesAndOnlySendsAppliedParameters() throws {
        let first = Date(timeIntervalSince1970: 1_788_192_000 - 1)
        let last = first.addingTimeInterval(1)
        let period = try XCTUnwrap(LedgerStatisticsPeriod.range(start: first, end: last))
        XCTAssertEqual(LedgerStatisticsFilter(period: period).path, "/stats/report?kind=custom&start=2026-08-31&end=2026-09-01")
        XCTAssertNil(LedgerStatisticsPeriod.range(start: last, end: first))
        XCTAssertEqual(LedgerStatisticsFilter(period: .year(2024)).path, "/stats/report?kind=year&year=2024")
        XCTAssertEqual(LedgerStatisticsFilter(period: .last30).path, "/stats/report?kind=last30")
        XCTAssertEqual(LedgerStatisticsFilter().path, "/stats/report?kind=month")
    }

    func testLeapYearAndInclusiveCustomRangeMatchOnlyWholeDays() throws {
        let formatter = ISO8601DateFormatter()
        func start(_ day: String) throws -> Int64 {
            LedgerBillDates.milliseconds(try XCTUnwrap(formatter.date(from: day + "T00:00:00+08:00")))
        }
        let year = try LedgerStatsWindow(kind: "year", from: start("2024-01-01"), to: start("2025-01-01"),
                                         timeZone: "Asia/Shanghai", label: "2024年", calculatedAt: start("2026-10-01"))
        XCTAssertTrue(LedgerStatisticsPeriod.year(2024).matches(year))
        XCTAssertFalse(LedgerStatisticsPeriod.year(nil).matches(year))
        let day = try LedgerStatsWindow(kind: "custom", from: start("2024-02-29"), to: start("2024-03-01"),
                                        timeZone: "Asia/Shanghai", label: "闰日", calculatedAt: start("2026-10-01"))
        XCTAssertTrue(LedgerStatisticsPeriod.custom(start: "2024-02-29", end: "2024-02-29").matches(day))
        XCTAssertFalse(LedgerStatisticsPeriod.custom(start: "2024-02-29", end: "2024-03-01").matches(day))
    }

    func testRollingWindowKeepsTheExactServerMillisecond() {
        let clock: Int64 = 1_702_592_000_001
        let window = LedgerStatsWindow(kind: "last30", from: 1_700_000_000_001, to: clock,
                                       timeZone: "Asia/Shanghai", label: "近30天", calculatedAt: clock)
        XCTAssertTrue(LedgerStatisticsPeriod.last30.matches(window))
        var changed = window
        changed.calculatedAt = clock + 1
        XCTAssertFalse(LedgerStatisticsPeriod.last30.matches(changed))
        changed.calculatedAt = .min
        XCTAssertFalse(LedgerStatisticsPeriod.last30.matches(changed))
    }

    func testRejectsStalePeriodsAndMalformedShare() throws {
        let report = try LedgerStatisticsFixture.report().validated(for: LedgerStatisticsFilter())
        XCTAssertThrowsError(try report.validated(for: .init(period: .month("2026-08"))))
        XCTAssertThrowsError(try report.validated(for: .init(period: .year(2026))))
        XCTAssertThrowsError(try report.validated(for: .init(accountID: "other")))
        for invalid in ["\"ratio\":1.2", "\"ratio\":-0.1"] {
            let json = LedgerStatisticsFixture.json.replacingOccurrences(of: "\"ratio\":0.8", with: invalid)
            XCTAssertThrowsError(try LedgerStatisticsFixture.report(json).validated(for: .init()))
        }
    }

    func testZeroAndNegativeBaselinesDoNotInventPercentages() {
        typealias Change = LedgerStatisticsReport.Change
        XCTAssertEqual(Change(deltaCents: 0, rate: nil).description, "持平")
        XCTAssertEqual(Change(deltaCents: -15, rate: nil).description, "减少 ¥0.15")
        XCTAssertEqual(Change(deltaCents: 1000, rate: nil).description, "增加 ¥10.00")
        XCTAssertTrue(Change(deltaCents: -5, rate: -0.001).description.hasPrefix("减少 ¥0.05 · "))
    }
}
