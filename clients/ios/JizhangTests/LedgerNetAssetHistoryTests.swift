import Foundation
import XCTest
@testable import Jizhang

final class LedgerNetAssetHistoryTests: XCTestCase {
    private let json = #"""
    {
      "months":1,"endMonth":"2026-09","accountId":null,"timeZone":"Asia/Shanghai","calculatedAt":1789876800000,
      "basis":"current-ledger-current-scope","openingBalancePolicy":"unknown-date-carried-back",
      "from":1788192000000,"to":1789876800001,"complete":false,"warnings":["期初日期未留存，数据不完整"],
      "availableAccounts":[{"id":"cash","name":"示例账户","disabled":true,"includeInAssets":true}],
      "opening":{"at":1788191999999,"assetsCents":10000,"liabilitiesCents":0,"netCents":10000},
      "closing":{"at":1789876800000,"assetsCents":9000,"liabilitiesCents":0,"netCents":9000},
      "asOfNow":{"at":1789876800000,"assetsCents":9000,"liabilitiesCents":0,"netCents":9000},
      "current":{"at":1789876800000,"assetsCents":9000,"liabilitiesCents":0,"netCents":9000},
      "changeCents":-1000,"futureEntryCount":0,"futureNetCents":0,
      "points":[{"month":"2026-09","at":1789876800000,"assetsCents":9000,"liabilitiesCents":0,"netCents":9000,"complete":false}],
      "contributions":[{"accountId":"cash","name":"示例账户","disabled":true,"includeInAssets":true,"openingBalanceEffectiveAt":null,
        "openingBalanceCents":10000,"closingBalanceCents":9000,"currentBalanceCents":9000,"changeCents":-1000}]
    }
    """#
    private var filter: LedgerNetAssetHistoryFilter { .init(months: 1, endMonth: "2026-09") }
    private func decode(_ text: String? = nil) throws -> LedgerNetAssetHistory {
        try JSONDecoder().decode(LedgerNetAssetHistory.self, from: Data((text ?? json).utf8))
    }
    func testAcceptsServerValuesAndKeepsIncompleteHistoryAndDisabledAccountsVisible() throws {
        let value = try decode().validated(for: filter)
        XCTAssertEqual(value.closing.netCents, 9000)
        XCTAssertEqual(value.changeCents, -1000)
        XCTAssertFalse(value.complete)
        XCTAssertTrue(value.contributions[0].disabled)
        XCTAssertNil(value.contributions[0].openingBalanceEffectiveAt)
    }
    func testMissingPricesAreOptionalAndCountsCannotBeNegative() throws {
        XCTAssertNil(try decode().validated(for: filter).points.first?.missingPriceCount)
        let tagged = json.replacingOccurrences(of: #""month":"2026-09""#, with: #""month":"2026-09","missingPriceCount":1"#)
        XCTAssertEqual(try decode(tagged).validated(for: filter).points.first?.missingPriceCount, 1)
        let broken = tagged.replacingOccurrences(of: #""missingPriceCount":1"#, with: #""missingPriceCount":-1"#)
        XCTAssertThrowsError(try decode(broken).validated(for: filter))
    }
    func testFilterFieldsKeepTheExactAccountAndAppliedMonth() {
        let fields = LedgerNetAssetHistoryFilter(months: 12, endMonth: "2026-09", accountID: "a+b &").fields
        XCTAssertEqual(fields.map { $0.0 }, ["months", "endMonth", "accountId"])
        XCTAssertEqual(fields.map { $0.1 }, ["12", "2026-09", "a+b &"])
        XCTAssertEqual(LedgerNetAssetHistoryFilter().fields.map { $0.0 }, ["months"])
    }
    func testBeijingMonthBoundaryAndLeapMonthShifting() {
        XCTAssertEqual(LedgerNetAssetHistoryFilter.month(at: 1788191999999), "2026-08")
        XCTAssertEqual(LedgerNetAssetHistoryFilter.month(at: 1788192000000), "2026-09")
        XCTAssertEqual(LedgerNetAssetHistoryFilter.shifted("2028-03", by: -1), "2028-02")
        XCTAssertEqual(LedgerNetAssetHistoryFilter.shifted("2026-01", by: -1), "2025-12")
        XCTAssertNil(LedgerNetAssetHistoryFilter.shifted("2000-01", by: -1))
        XCTAssertNil(LedgerNetAssetHistoryFilter.shifted("2026-13", by: -1))
    }
    func testRejectsWrongScopeRangeBasisAndInconsistentAmounts() throws {
        for source in [
            json.replacingOccurrences(of: #""accountId":null"#, with: #""accountId":"cash""#),
            json.replacingOccurrences(of: "Asia/Shanghai", with: "UTC"),
            json.replacingOccurrences(of: "current-ledger-current-scope", with: "unsupported"),
            json.replacingOccurrences(of: #""changeCents":-1000"#, with: #""changeCents":-999"#),
            json.replacingOccurrences(of: #""futureNetCents":0"#, with: #""futureNetCents":10"#),
            json.replacingOccurrences(of: #""netCents":9000"#, with: #""netCents":9001"#),
            json.replacingOccurrences(of: #""complete":false"#, with: #""complete":true"#),
            json.replacingOccurrences(of: #""month":"2026-09""#, with: #""month":"2026-08""#),
            json.replacingOccurrences(of: #""openingBalanceCents":10000"#, with: #""openingBalanceCents":10001"#),
            json.replacingOccurrences(of: #""includeInAssets":true"#, with: #""includeInAssets":false"#),
        ] {
            XCTAssertThrowsError(try decode(source).validated(for: filter))
        }
        XCTAssertThrowsError(try decode().validated(for: .init(months: 6)))
    }
    func testRejectsOversizedMoneyWithoutIntegerOverflow() throws {
        let source = json.replacingOccurrences(of: #""assetsCents":9000"#, with: #""assetsCents":9223372036854775807"#)
        XCTAssertThrowsError(try decode(source).validated(for: filter))
    }
}
