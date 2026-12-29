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
      "summary":{"incomeCents":995000,"expenseCents":15500,"refundIncomeCents":3000,"salaryIncomeCents":980000,"surplusCents":979500,"expenseCount":2,"incomeCount":2,"categorizedIncomeCents":15000,
        "ordinaryIncomeCents":12000,"incomeExcludingRefundsCents":992000,"netConsumptionCents":12500},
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
        {"month":"2026-09","monthStart":1788192000000,"incomeCents":995000,"netExpenseCents":15500,"salaryIncomeCents":980000,"refundIncomeCents":3000,"surplusCents":979500,
         "ordinaryIncomeCents":12000,"incomeExcludingRefundsCents":992000,"netConsumptionCents":12500}
      ]}
    }
    """

    static let calendar = """
    {"items":[
      {"day":"2026-09-03","expenseCents":3000,"incomeCents":983000,"count":3},
      {"day":"2026-09-02","expenseCents":0,"incomeCents":12000,"count":1},
      {"day":"2026-09-01","expenseCents":12500,"incomeCents":0,"count":1}
    ]}
    """

    static let dayPreview = """
    {"items":[
      {"source":"salary","id":"pay","kind":"salary","accountId":"cash","date":1788393600000,"amountCents":980000,"note":""},
      {"source":"transaction","id":"return","kind":"refund","categoryId":"refund","accountId":"cash","date":1788390000000,"amountCents":3000,"note":""},
      {"source":"transaction","id":"ride","kind":"expense","categoryId":"transport","accountId":"cash","date":1788386400000,"amountCents":3000,"note":"通勤"}
    ],"total":3,"limit":3,"offset":0,"revision":"fixture",
    "summary":{"incomeCents":983000,"expenseCents":3000,"salaryIncomeCents":980000,"refundIncomeCents":3000,"surplusCents":980000,"transferCents":0}}
    """

    static let refundMonth = """
    {"items":[{"month":"2026-10","monthStart":1790784000000,"incomeCents":3000,"netExpenseCents":0,
      "salaryIncomeCents":0,"refundIncomeCents":3000,"surplusCents":3000,
      "ordinaryIncomeCents":0,"incomeExcludingRefundsCents":0,"netConsumptionCents":-3000}]}
    """

    static func report(_ source: String = json) throws -> LedgerStatisticsReport {
        try JSONDecoder().decode(LedgerStatisticsReport.self, from: Data(source.utf8))
    }
}

final class LedgerStatisticsTests: XCTestCase {
    func testIncomeBreakdownIsSeparateFromCategoryIncomeAndGrossExpenses() throws {
        let report = try LedgerStatisticsFixture.report().validated(for: .init())
        let amounts = try XCTUnwrap(report.summary.breakdown)
        XCTAssertEqual(amounts, report.trend.items.last?.breakdown)
        XCTAssertEqual(amounts.ordinaryIncomeCents, 12_000)
        XCTAssertEqual(amounts.salaryIncomeCents, 980_000)
        XCTAssertEqual(amounts.incomeExcludingRefundsCents, 992_000)
        XCTAssertEqual(amounts.refundIncomeCents, 3_000)
        XCTAssertEqual(amounts.netConsumptionCents, 12_500)
        XCTAssertEqual(report.summary.categorizedIncomeCents, 15_000)
        XCTAssertEqual(report.trend.items.last?.netExpenseCents, 15_500)
        XCTAssertEqual(StatisticsFlow(report.summary).expense, 15_500)
    }

    func testRefundOnlyMonthCanShowNegativeConsumptionWithoutExposingItsSignWhenHidden() throws {
        let trend = try JSONDecoder().decode(LedgerTrend.self, from: Data(LedgerStatisticsFixture.refundMonth.utf8))
        let amounts = try XCTUnwrap(trend.items.last?.breakdown)
        XCTAssertEqual(amounts.netConsumptionCents, -3_000)
        XCTAssertEqual(amounts.incomeExcludingRefundsCents, 0)
        XCTAssertEqual(trend.items.last?.surplusCents, 3_000)
        XCTAssertEqual(HomePrivacyPresentation.money(amounts.netConsumptionCents, hidden: false, wrapping: true), "¥-30.00")
        XCTAssertEqual(HomePrivacyPresentation.money(amounts.netConsumptionCents, hidden: true, wrapping: true), "••••")
    }

    func testLegacyPartialAndContradictoryBreakdownsNeverSupplyInventedAmounts() throws {
        let fields = #""ordinaryIncomeCents":12000,"incomeExcludingRefundsCents":992000,"netConsumptionCents":12500"#
        for replacement in [
            #""legacy":true"#, #""netConsumptionCents":12500"#,
            fields.replacingOccurrences(of: "12000", with: "15000"),
            fields.replacingOccurrences(of: "992000", with: "995000"),
            fields.replacingOccurrences(of: "12500", with: "15500"),
        ] {
            let json = LedgerStatisticsFixture.json.replacingOccurrences(of: fields, with: replacement)
            let report = try LedgerStatisticsFixture.report(json).validated(for: .init())
            XCTAssertNil(report.summary.breakdown)
            XCTAssertNil(report.trend.items.last?.breakdown)
            XCTAssertEqual(report.summary.refundIncomeCents, 3000)
            XCTAssertEqual(report.summary.surplusCents, 979_500)
        }
        let oldHome = #"{"month":"2026-10","monthStart":1790784000000,"incomeCents":3000,"netExpenseCents":0}"#
        let oldPoint = try JSONDecoder().decode(LedgerTrendPoint.self, from: Data(oldHome.utf8))
        XCTAssertNil(oldPoint.breakdown)
        XCTAssertNil(oldPoint.surplusCents)
    }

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

    func testChartPreviewAndReleaseLeaveTheReportUnchanged() throws {
        let trend = try LedgerStatisticsFixture.report().trend
        let filter = LedgerStatisticsFilter(period: .year(2026), accountID: "cash")
        XCTAssertEqual(trend.preview(month: "2026-08", filter: filter)?.incomeCents, 29_300)
        XCTAssertEqual(trend.preview(month: nil, filter: filter)?.month, "2026-09")
        XCTAssertEqual(filter.path, "/stats/report?kind=year&year=2026&accountId=cash")
        let august = LedgerStatisticsFilter(period: .month("2026-08"))
        XCTAssertEqual(trend.preview(month: "2025-12", filter: august)?.month, "2026-08")
    }

    func testMonthRowChangesPeriodWithoutLosingAccount() throws {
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

extension LedgerStatisticsTests {
    func testStatisticsModesKeepReportScopeSeparateFromPresentation() throws {
        XCTAssertEqual(LedgerStatisticsMode.allCases, [.categories, .flow, .calendar])
        let filter = LedgerStatisticsFilter(period: .month("2026-09"), accountID: "card")
        let window = try LedgerStatisticsFixture.report().window
        let month = StatisticsMonth(window: window, accountID: filter.accountID, cursor: nil)
        XCTAssertEqual(month.title, "2026年9月")
        XCTAssertEqual(month.days.count, 30)
        XCTAssertEqual(month.firstWeekday, 1)
        XCTAssertNil(month.previous)
        XCTAssertNil(month.next)
        XCTAssertTrue(month.path.contains("accountId=card"))
        XCTAssertTrue(month.path.hasPrefix("/ledger-entries/daily-summary?"))
        XCTAssertFalse(month.path.contains("type="))
        XCTAssertTrue(month.path.contains("timeZone=Asia/Shanghai") || month.path.contains("timeZone=Asia%2FShanghai"))
        let day = month.days[1]
        XCTAssertEqual(day.id, "2026-09-02")
        XCTAssertEqual(month.query(for: day).path(limit: 3),
                       "/ledger-entries?kind=cashflow&limit=3&offset=0&accountId=card&from=1788278400000&to=1788364800000")
        XCTAssertEqual(filter.path, "/stats/report?kind=month&month=2026-09&accountId=card")
    }

    func testCompactLabelsKeepExactCentsAndGroupThousands() {
        XCTAssertEqual(StatisticsSlice.compactAmount(0), "¥0")
        XCTAssertEqual(StatisticsSlice.compactAmount(1), "¥0.01")
        XCTAssertEqual(StatisticsSlice.compactAmount(100_000), "¥1,000")
        XCTAssertEqual(StatisticsSlice.compactAmount(100_010), "¥1,000.10")
        XCTAssertEqual(StatisticsSlice.compactAmount(9_007_199_254_740_991), "¥90,071,992,547,409.91")
    }

    func testCalendarLabelsShowTheSameDigitsForBothDirections() {
        let examples: [(Int64, String)] = [
            (1, "0.01"), (9_999, "99.99"), (10_000, "100"), (12_500, "125"),
            (12_540, "125.40"), (12_545, "125.45"), (99_999, "999.99"),
            (100_000, "1000"), (999_999, "9999.99")
        ]
        for kind in LedgerBillKind.allCases {
            XCTAssertEqual(StatisticsCalendarAmount.label(0, kind: kind), "")
            let sign = kind == .income ? "+" : "−"
            for (cents, digits) in examples {
                XCTAssertEqual(StatisticsCalendarAmount.label(cents, kind: kind), sign + digits)
            }
        }
    }

    func testCalendarLargeAmountsRoundOnlyTheGridLabelAndPromoteUnits() {
        let examples: [(Int64, String)] = [
            (1_000_000, "1万"), (1_120_000, "1.12万"), (1_124_999, "1.12万"),
            (1_125_000, "1.13万"), (12_345_678, "12.35万"), (123_456_789, "123.5万"),
            (9_999_499_999, "9999万"), (9_999_500_000, "1亿"),
            (12_345_678_900, "1.23亿"), (100_000_000_000_000, "1万亿"),
            (9_007_199_254_740_991, "90.07万亿")
        ]
        for (cents, digits) in examples {
            XCTAssertEqual(StatisticsCalendarAmount.label(cents, kind: .income), "+" + digits)
            XCTAssertEqual(StatisticsCalendarAmount.label(cents, kind: .expense), "−" + digits)
        }
        XCTAssertEqual(LedgerFormat.money(1_125_000), "¥11,250.00")
    }

    func testCalendarAndDrilldownAgreeOnIncomeExpensesAndAccount() throws {
        let window = try LedgerStatisticsFixture.report().window
        let month = StatisticsMonth(window: window, accountID: "cash", cursor: nil)
        let page = try JSONDecoder().decode(LedgerDaySummaryPage.self, from: Data(LedgerStatisticsFixture.calendar.utf8))
        let days = try month.summaries(page)
        XCTAssertEqual(days["2026-09-01"]?.expenseCents, 12_500)
        XCTAssertEqual(days["2026-09-02"]?.incomeCents, 12_000)
        let day = month.days[2]
        let query = month.query(for: day)
        let summary = try XCTUnwrap(days[day.id])
        func preview(_ json: String) throws -> [LedgerEntry] {
            let page = try JSONDecoder().decode(LedgerEntriesPage.self, from: Data(json.utf8))
            return try summary.preview(page, for: query)
        }
        let json = LedgerStatisticsFixture.dayPreview
        XCTAssertEqual(try preview(json).map(\.kind), [.salary, .refund, .expense])
        XCTAssertThrowsError(try preview(json.replacingOccurrences(of: "cash", with: "bank")))
        XCTAssertThrowsError(try preview(json.replacingOccurrences(of: "1788393600000", with: String(day.to))))
        XCTAssertThrowsError(try preview(json.replacingOccurrences(of: #""total":3"#, with: #""total":4"#)))
        let changed = json.replacingOccurrences(of: "983000", with: "983001")
            .replacingOccurrences(of: #""surplusCents":980000"#, with: #""surplusCents":980001"#)
        XCTAssertThrowsError(try preview(changed))
    }

    func testTreemapUsesActualSharesAndGroupsOnlyTail() throws {
        let shares = [0.4, 0.2, 0.16, 0.1, 0.08, 0.05, 0.01]
        let items = shares.enumerated().map { index, ratio in
            LedgerStatisticsReport.Category(categoryId: String(index), categoryName: "项目",
                                            amountCents: Int64((ratio * 100).rounded()), ratio: ratio)
        }
        let slices = StatisticsSlice.make(items)
        XCTAssertEqual(slices.count, 5)
        XCTAssertEqual(slices.compactMap { $0.category?.id }, ["0", "1", "2", "3"])
        XCTAssertEqual(slices[4].share, 0.14, accuracy: 1e-12)
        for count in 0...7 {
            let group = StatisticsSlice.make(Array(items.prefix(count)))
            let rects = StatisticsSlice.rectangles(group, size: CGSize(width: 300, height: 200))
            XCTAssertEqual(rects.count, min(count, 5))
            let total = group.reduce(0.0) { $0 + $1.share }
            for (index, rect) in rects.enumerated() {
                XCTAssertEqual(Double(rect.width * rect.height / 60_000), group[index].share / total, accuracy: 1e-10)
                XCTAssertLessThanOrEqual(rect.maxX, 300.0001)
                XCTAssertLessThanOrEqual(rect.maxY, 200.0001)
            }
        }
    }

    func testFlowZeroSurplusAndShortfall() throws {
        func flow(_ income: Int64, _ expense: Int64) -> StatisticsFlow {
            StatisticsFlow(.init(incomeCents: income, expenseCents: expense, surplusCents: income - expense,
                                 salaryIncomeCents: 0, refundIncomeCents: 0, categorizedIncomeCents: income,
                                 incomeCount: 0, expenseCount: 0))
        }
        XCTAssertNil(flow(0, 0).rate)
        XCTAssertEqual(flow(0, 0).firstShare, 0)
        XCTAssertNil(flow(0, 500).rate)
        XCTAssertTrue(flow(0, 500).deficit)
        XCTAssertEqual(flow(0, 500).firstShare, 0)
        XCTAssertEqual(flow(250, 500).firstShare, 0.5)
        XCTAssertEqual(flow(250, 500).rate, -1)
        XCTAssertEqual(flow(500, 500).firstShare, 0)
        XCTAssertFalse(flow(500, 500).deficit)
        XCTAssertEqual(flow(500, 0).firstShare, 1)
        XCTAssertEqual(flow(500, 100).firstShare, 0.8)
        let actual = StatisticsFlow(try LedgerStatisticsFixture.report().summary)
        XCTAssertEqual(actual.income, 995_000)
        XCTAssertEqual(actual.expense, 15_500)
        XCTAssertEqual(actual.surplus, 979_500)
    }

    func testCalendarCanPagePastTrendLimitAndIncludesLeapDay() throws {
        let start = try XCTUnwrap(LedgerDaySummaryPage.dayStart("2023-01-29"))
        let end = try XCTUnwrap(LedgerDaySummaryPage.dayStart("2024-03-02"))
        let window = LedgerStatsWindow(kind: "custom", from: start, to: end,
                                       timeZone: "Asia/Shanghai", label: "跨年", calculatedAt: end)
        var month = StatisticsMonth(window: window, accountID: "bank", cursor: nil)
        XCTAssertEqual(month.days.filter(\.included).count, 1)
        XCTAssertNil(month.next)
        var count = 1
        while let prev = month.previous, count < 20 {
            let boundary = month.from
            month = StatisticsMonth(window: window, accountID: "bank", cursor: prev)
            XCTAssertEqual(month.to, boundary)
            XCTAssertEqual(month.next, boundary)
            XCTAssertLessThanOrEqual(month.to - month.from, LedgerBillDates.maximumSummarySpan)
            if count == 1 {
                XCTAssertEqual(month.days.count, 29)
                XCTAssertEqual(month.days.last?.id, "2024-02-29")
            }
            count += 1
        }
        XCTAssertEqual(count, 15)
        XCTAssertEqual(month.from, start)
        XCTAssertEqual(month.days.filter(\.included).count, 3)
    }

    func testRollingCalendarKeepsPartialDaysAndRejectsUnrelatedBuckets() throws {
        let start = try XCTUnwrap(LedgerDaySummaryPage.dayStart("2026-08-31")) + 12_345
        let end = start + 30 * 86_400_000
        let window = LedgerStatsWindow(kind: "last30", from: start, to: end, timeZone: "Asia/Shanghai",
                                       label: "近30天", calculatedAt: end)
        let last = StatisticsMonth(window: window, accountID: "card", cursor: nil)
        let first = StatisticsMonth(window: window, accountID: "card", cursor: last.previous)
        XCTAssertEqual(first.from, start)
        XCTAssertEqual(first.to, last.from)
        XCTAssertEqual(first.days.last?.from, start)
        XCTAssertEqual(last.days.last?.to, end)
        XCTAssertEqual(first.days.filter(\.included).count, 1)
        XCTAssertEqual(last.to - (try XCTUnwrap(last.days.last)).from, 12_345)
        XCTAssertTrue(first.path.contains("from=\(start)"))
        let item = LedgerDaySummaryPage.Item(day: "2026-08-31", expenseCents: 900, incomeCents: 0, count: 1)
        let page = LedgerDaySummaryPage(items: [item], searchVersion: nil, searchRevision: nil)
        XCTAssertEqual(try first.summaries(page)[item.day]?.expenseCents, 900)
        XCTAssertThrowsError(try last.summaries(page))
        XCTAssertThrowsError(try first.summaries(.init(items: [item, item], searchVersion: nil, searchRevision: nil)))
        let income = LedgerDaySummaryPage.Item(day: item.day, expenseCents: 0, incomeCents: 1, count: 1)
        XCTAssertEqual(try first.summaries(.init(items: [income], searchVersion: nil, searchRevision: nil))[item.day]?.incomeCents, 1)
        let mixed = LedgerDaySummaryPage.Item(day: item.day, expenseCents: 900, incomeCents: 125, count: 2)
        let values = try first.summaries(.init(items: [mixed], searchVersion: nil, searchRevision: nil))
        XCTAssertEqual(values[item.day], LedgerDaySummary(day: item.day, expenseCents: 900, incomeCents: 125, count: 2))
        let empty = LedgerDaySummaryPage.Item(day: item.day, expenseCents: 0, incomeCents: 0, count: 0)
        XCTAssertThrowsError(try first.summaries(.init(items: [empty], searchVersion: nil, searchRevision: nil)))
    }
}
