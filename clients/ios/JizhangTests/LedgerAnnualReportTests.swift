import Foundation
import XCTest
@testable import Jizhang

enum AnnualReportFixture {
    static let filter = LedgerStatisticsFilter(period: .year(2024), accountID: "a+b")
    static let json: String = {
        // Twelve Beijing midnights in a leap year. A January refund is income exactly once.
        let starts: [Int64] = [1704038400000, 1706716800000, 1709222400000, 1711900800000,
                               1714492800000, 1717171200000, 1719763200000, 1722441600000,
                               1725120000000, 1727712000000, 1730390400000, 1732982400000]
        let items = starts.enumerated().map { index, start in
            let month = String(format: "2024-%02d", index + 1)
            let refund = index == 0 ? 500 : 0
            return """
            {"month":"\(month)","monthStart":\(start),"incomeCents":10000,"netExpenseCents":2500,
             "salaryIncomeCents":\(10000 - refund),"refundIncomeCents":\(refund),"surplusCents":7500,
             "ordinaryIncomeCents":0,"incomeExcludingRefundsCents":\(10000 - refund),"netConsumptionCents":\(2500 - refund)}
            """
        }.joined(separator: ",")
        return """
        {"accountId":"a+b",
         "window":{"kind":"year","from":1704038400000,"to":1735660800000,"label":"2024年","timeZone":"Asia/Shanghai","calculatedAt":1735660800000},
         "previousWindow":{"kind":"year","from":1672502400000,"to":1704038400000,"label":"2023年","timeZone":"Asia/Shanghai","calculatedAt":1735660800000},
         "summary":{"incomeCents":120000,"expenseCents":30000,"surplusCents":90000,"salaryIncomeCents":119500,"refundIncomeCents":500,
                    "ordinaryIncomeCents":0,"incomeExcludingRefundsCents":119500,"netConsumptionCents":29500,"categorizedIncomeCents":500,"incomeCount":1,"expenseCount":12},
         "previous":{"incomeCents":100000,"expenseCents":20000,"surplusCents":80000},
         "changes":{"income":{"deltaCents":20000,"rate":0.2},"expense":{"deltaCents":10000,"rate":0.5},"surplus":{"deltaCents":10000,"rate":0.125}},
         "incomeCategories":[{"categoryId":"refund","categoryName":"退款","amountCents":500,"ratio":1}],
         "expenseCategories":[{"categoryId":"food","categoryName":"餐饮","amountCents":30000,"ratio":1}],
         "trend":{"truncated":false,"items":[\(items)]},
         "annual":{"recordedMonths":12,"previousRecordedMonths":12,"comparable":true,"surplusRate":0.75,"futureEntryCount":0,
          "netAssets":{"complete":false,"changeCents":88000,
           "opening":{"at":1704038399999,"assetsCents":0,"liabilitiesCents":10000,"netCents":-10000},
           "closing":{"at":1735660799999,"assetsCents":78000,"liabilitiesCents":0,"netCents":78000}}}}
        """
    }()

    static func read(_ source: String = json) throws -> LedgerStatisticsReport {
        try JSONDecoder().decode(LedgerStatisticsReport.self, from: Data(source.utf8)).validated(for: filter)
    }
}

final class LedgerAnnualReportTests: XCTestCase {
    func testAnnualDrilldownsCarryTheDisplayedYearAndAccount() throws {
        let report = try AnnualReportFixture.read()
        XCTAssertEqual(report.annual?.surplusRate, 0.75)
        XCTAssertEqual(report.annual?.netAssets?.changeCents, 88000)
        XCTAssertEqual(report.annualLedgerQuery(.refund).path(),
                       "/ledger-entries?kind=refund&limit=50&offset=0&accountId=a%2Bb&from=1704038400000&to=1735660800000")
        XCTAssertEqual(report.annualLedgerQuery(.cashflow, previous: true).scope,
                       LedgerBillQuery(accountId: "a+b", from: 1672502400000, to: 1704038400000))
        XCTAssertEqual(report.annualHistoryFilter, .init(months: 12, endMonth: "2024-12", accountID: "a+b"))
    }

    func testRejectsDriftInMonthTotalsRatesCategoriesAndNetAssets() throws {
        for (before, after) in [
            (#""incomeCents":10000,"#, #""incomeCents":10001,"#),
            (#""surplusCents":7500"#, #""surplusCents":7501"#),
            (#""amountCents":30000"#, #""amountCents":29999"#),
            (#""recordedMonths":12"#, #""recordedMonths":11"#),
            (#""previousRecordedMonths":12"#, #""previousRecordedMonths":0"#),
            (#""surplusRate":0.75"#, #""surplusRate":0.8"#),
            (#""rate":0.125"#, #""rate":0.15"#),
            (#""changeCents":88000"#, #""changeCents":90000"#),
            ("1735660799999", "1735660799998"), ("1709222400000", "1709222400001"),
            ("1672502400000", "1672502400001"), ("120000", "9223372036854775807")
        ] {
            let altered = AnnualReportFixture.json.replacingOccurrences(of: before, with: after)
            XCTAssertThrowsError(try AnnualReportFixture.read(altered), before)
        }
    }

    func testUnfinishedYearSuppressesFullYearRatesAndLimitsHistoryToElapsedMonths() throws {
        let json = AnnualReportFixture.json
            .replacingOccurrences(of: #""calculatedAt":1735660800000"#, with: #""calculatedAt":1725120000000"#)
            .replacingOccurrences(of: "1735660799999", with: "1725120000000")
            .replacingOccurrences(of: #""futureEntryCount":0"#, with: #""futureEntryCount":6"#)
        XCTAssertThrowsError(try AnnualReportFixture.read(json))
        let report = try AnnualReportFixture.read(json
            .replacingOccurrences(of: #""comparable":true"#, with: #""comparable":false"#)
            .replacingOccurrences(of: #""surplusRate":0.75"#, with: #""surplusRate":null"#))
        XCTAssertNil(report.displaySurplusRate)
        XCTAssertEqual(report.annualHistoryFilter, .init(months: 9, endMonth: "2024-09", accountID: "a+b"))
    }

    func testLegacyAnnualSummaryRemainsReadableWithoutInventingRatesOrAssets() throws {
        let legacy = AnnualReportFixture.json.replacingOccurrences(of: #""annual":"#, with: #""ignored":"#)
        let report = try AnnualReportFixture.read(legacy)
        XCTAssertEqual(report.summary.surplusCents, 90000)
        XCTAssertNil(report.annual)
        XCTAssertNil(report.displaySurplusRate)
        XCTAssertNil(report.annualHistoryFilter)
    }
}
