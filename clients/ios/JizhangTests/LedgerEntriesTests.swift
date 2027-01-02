import Foundation
import XCTest
@testable import Jizhang

enum LedgerEntriesFixture {
    static let salary = #"{"source":"salary","id":"same","kind":"salary","accountId":"cash","date":1797307200000,"amountCents":800000,"note":"十二月工资","updatedAt":1}"#
    static let refund = #"{"source":"transaction","id":"same","kind":"refund","categoryId":"refund","accountId":"cash","date":1797307200000,"amountCents":3000,"note":"两笔订单退款","updatedAt":2}"#
    static let transfer = #"{"source":"transfer","id":"same","kind":"transfer","fromAccountId":"cash","toAccountId":"bank","date":1797307200000,"amountCents":1000,"note":"","updatedAt":3}"#
    static let food = #"{"source":"transaction","id":"food","kind":"expense","categoryId":"food","accountId":"cash","date":1797307199000,"amountCents":6000,"note":"午餐","updatedAt":4}"#
    static let other = #"{"source":"transaction","id":"other","kind":"expense","categoryId":"food","accountId":"cash","date":1797307198000,"amountCents":4000,"note":"晚餐","updatedAt":5}"#
    static let rows = [salary, refund, transfer, food, other]
    static let accounts = #"{"items":[{"id":"cash","name":"日常账户","initialBalanceCents":0,"isBuiltin":true,"type":0},{"id":"bank","name":"储蓄卡","initialBalanceCents":0,"isBuiltin":false,"type":1}]}"#
    static let categories = #"{"items":[{"id":"food","name":"餐饮","type":0,"parentId":null,"icon":"food","color":8355711,"isBuiltin":true}]}"#

    static func page(offset: Int = 0, limit: Int = 50, revision: String = "first") -> String {
        let items = rows.dropFirst(offset).prefix(limit).joined(separator: ",")
        return #"{"items":[\#(items)],"limit":\#(limit),"offset":\#(offset),"total":5,"revision":"\#(revision)","summary":{"incomeCents":803000,"refundIncomeCents":3000,"salaryIncomeCents":800000,"expenseCents":10000,"transferCents":1000,"surplusCents":793000}}"#
    }

    static func fixedExpenses(limit: Int = 50) -> String {
        let items = [food, other].prefix(limit).joined(separator: ",")
        return #"{"items":[\#(items)],"limit":\#(limit),"offset":0,"total":2,"revision":"fixture","summary":{"incomeCents":0,"refundIncomeCents":0,"salaryIncomeCents":0,"expenseCents":10000,"transferCents":0,"surplusCents":-10000,"netConsumptionCents":10000}}"#
    }
}

final class LedgerEntriesTests: XCTestCase {
    private typealias Fixture = LedgerEntriesFixture

    func testBillsLinkOnlyCarriesAccountAndExactDateRange() throws {
        let bills = LedgerBillQuery(text: "午餐", type: 0, accountId: "a+b", categoryId: "food", tag: "餐饮", from: 1, to: 2)
        var query = LedgerEntriesQuery(bills: bills)
        XCTAssertEqual(query.scope, LedgerBillQuery(accountId: "a+b", from: 1, to: 2))
        XCTAssertEqual(query.path(), "/ledger-entries?kind=all&limit=50&offset=0&accountId=a%2Bb&from=1&to=2")
        query.filter = .income
        XCTAssertEqual(query.path(offset: 50), "/ledger-entries?kind=income&limit=50&offset=50&accountId=a%2Bb&from=1&to=2")
        XCTAssertEqual(bills.categoryId, "food")
    }

    func testSourceControlsIdentityAndDestinationEvenWhenIDsMatch() throws {
        var query = LedgerEntriesQuery(bills: LedgerBillQuery())
        let page = try JSONDecoder().decode(LedgerEntriesPage.self, from: Data(Fixture.page().utf8))
        try page.validate(query: query, offset: 0, limit: 50)
        XCTAssertEqual(Set(page.items.prefix(3).map(\.id)).count, 3)
        guard case .salary("cash") = page.items[0].destination,
              case .bill("refund", "cash") = page.items[1].destination,
              case .transfer(let transfer) = page.items[2].destination else { return XCTFail("来源与详情不匹配") }
        XCTAssertEqual(transfer.id, "same")
        XCTAssertEqual(transfer.updatedAt, 3)
        XCTAssertNil(page.items[2].direction)
        query.filter = .income
        XCTAssertEqual(page.items.filter { $0.matches(query) }.map(\.kind), [.salary, .refund])
        query.filter = .cashflow
        XCTAssertEqual(page.items.filter { $0.matches(query) }.map(\.kind), [.salary, .refund, .expense, .expense])
        XCTAssertThrowsError(try page.validate(query: query, offset: 0, limit: 50))
        query.filter = .all
        query.scope.accountId = "bank"
        XCTAssertEqual(page.items.filter { $0.matches(query) }.map(\.kind), [.transfer])
        query.scope.accountId = "cash"
        query.scope.to = page.items[0].date
        XCTAssertEqual(page.items.filter { $0.matches(query) }.count, 2)
        XCTAssertThrowsError(try page.validate(query: query, offset: 0, limit: 50))
    }

    func testRejectsWrongSourceDuplicatedOrMisorderedPageAndInconsistentTotals() throws {
        let query = LedgerEntriesQuery(bills: LedgerBillQuery())
        let json = Fixture.page()
        for invalid in [
            json.replacingOccurrences(of: #""kind":"salary""#, with: #""kind":"ordinary""#),
            json.replacingOccurrences(of: Fixture.salary, with: Fixture.refund),
            json.replacingOccurrences(of: Fixture.salary + "," + Fixture.refund, with: Fixture.refund + "," + Fixture.salary),
            json.replacingOccurrences(of: "793000", with: "803000"),
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(LedgerEntriesPage.self, from: Data(invalid.utf8))
                .validate(query: query, offset: 0, limit: 50))
        }
    }

    func testReportSourcesNeverDoubleCountSalaryCategoryOrRefund() throws {
        let rows = Fixture.rows + [
            Fixture.refund.replacingOccurrences(of: #""kind":"refund""#, with: #""kind":"salary""#)
                .replacingOccurrences(of: "same", with: "categorized"),
            Fixture.refund.replacingOccurrences(of: #""kind":"refund""#, with: #""kind":"ordinary""#)
                .replacingOccurrences(of: "same", with: "other-income")
        ]
        let entries = try rows.map { try JSONDecoder().decode(LedgerEntry.self, from: Data($0.utf8)) }
        func ids(_ filter: LedgerEntriesQuery.Filter) -> [String] {
            let query = LedgerEntriesQuery(bills: LedgerBillQuery(accountId: "cash"), filter: filter)
            return entries.filter { $0.matches(query) }.map(\.id.record)
        }
        XCTAssertEqual(ids(.standaloneIncome), ["same"])
        XCTAssertEqual(ids(.categorizedIncome), ["same", "categorized", "other-income"])
        XCTAssertEqual(ids(.incomeExcludingRefunds), ["same", "categorized", "other-income"])
        XCTAssertEqual(ids(.salary), ["same", "categorized"])
        XCTAssertEqual(ids(.netConsumption), ["same", "food", "other"])
        XCTAssertEqual(ids(.transfer), ["same"])
        XCTAssertEqual(ids(.fixedExpense), ["food", "other"])
        let ranked = LedgerEntriesQuery(bills: LedgerBillQuery(), filter: .categorizedIncome)
        XCTAssertFalse(entries[0].matches(ranked))
        XCTAssertTrue(entries[1].matches(ranked))
        let excluding = LedgerEntriesQuery(bills: LedgerBillQuery(), filter: .incomeExcludingRefunds)
        XCTAssertTrue(entries[0].matches(excluding))
        XCTAssertFalse(entries[1].matches(excluding))
    }

    func testNetConsumptionChecksServerAmountIncludingNegativeRefundOnlyMonth() throws {
        let query = LedgerEntriesQuery(bills: LedgerBillQuery(), filter: .netConsumption)
        let json = #"{"items":[\#(Fixture.refund)],"limit":50,"offset":0,"total":1,"revision":"fixture","summary":{"incomeCents":3000,"refundIncomeCents":3000,"salaryIncomeCents":0,"expenseCents":0,"transferCents":0,"surplusCents":3000,"netConsumptionCents":-3000}}"#
        let page = try JSONDecoder().decode(LedgerEntriesPage.self, from: Data(json.utf8))
        try page.validate(query: query, offset: 0, limit: 50)
        XCTAssertEqual(page.summary.amount(for: query.filter), -3000)
        for bad in [json.replacingOccurrences(of: "-3000", with: "3000"),
                    json.replacingOccurrences(of: #","netConsumptionCents":-3000"#, with: ""),
                    json.replacingOccurrences(of: Fixture.refund, with: Fixture.salary)] {
            XCTAssertThrowsError(try JSONDecoder().decode(LedgerEntriesPage.self, from: Data(bad.utf8))
                .validate(query: query, offset: 0, limit: 50))
        }
    }

    func testMonthlyReconciliationUsesFullCountAndOnlyComparesOriginalScope() throws {
        let original = LedgerEntriesQuery(bills: LedgerBillQuery(accountId: "cash", from: 1796054400000,
                                                                to: 1798732800000), filter: .fixedExpense)
        let page = try JSONDecoder().decode(LedgerEntriesPage.self, from: Data(Fixture.fixedExpenses(limit: 1).utf8))
        try page.validate(query: original, offset: 0, limit: 1)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertNil(page.changeNotice(query: original, original: original, expectedCents: nil, expectedCount: 2))
        XCTAssertNotNil(page.changeNotice(query: original, original: original, expectedCents: nil, expectedCount: 3))
        XCTAssertNil(page.changeNotice(query: original, original: original, expectedCents: 10000, expectedCount: nil))
        XCTAssertNotNil(page.changeNotice(query: original, original: original, expectedCents: 6000, expectedCount: nil))
        var account = original, date = original, kind = original
        account.scope.accountId = nil
        date.scope.from = nil
        kind.filter = .expense
        for changed in [account, date, kind] {
            XCTAssertNil(page.changeNotice(query: changed, original: original, expectedCents: nil, expectedCount: 3))
        }
    }

    func testHomeUsesReturnedBeijingMonthAcrossNewYear() throws {
        let raw = #"{"month":"2026-12","monthStart":1796054400000,"incomeCents":800000,"netExpenseCents":10000}"#
        let point = try JSONDecoder().decode(LedgerTrendPoint.self, from: Data(raw.utf8))
        XCTAssertEqual(point.ledgerQuery(.income)?.path(),
                       "/ledger-entries?kind=income&limit=50&offset=0&from=1796054400000&to=1798732800000")
        let bad = raw.replacingOccurrences(of: "2026-12", with: "2027-01")
        XCTAssertNil(try JSONDecoder().decode(LedgerTrendPoint.self, from: Data(bad.utf8)).ledgerQuery(.income))
    }

    @MainActor private func makeAPI() throws -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreMockURLProtocol.self]
        return try APIClient(baseURL: ServerAddress.parse("https://example.com"),
                             credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: config)
    }

    private func serve(revision: String = "first", status: Int = 200) {
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            let json: String
            switch url.path {
            case "/api/v1/ledger-entries":
                let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let offset = try XCTUnwrap(params.first { $0.name == "offset" }?.value.flatMap(Int.init))
                json = Fixture.page(offset: offset, limit: 2, revision: revision)
            case "/api/v1/accounts": json = Fixture.accounts
            case "/api/v1/categories": json = Fixture.categories
            default: throw URLError(.badURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                         headerFields: ["Content-Type": "application/json"]))
            return (response, Data(json.utf8))
        }
    }

    @MainActor func testLoadsFullScopeSummaryAndRejectsChangedPageUntilReload() async throws {
        let api = try makeAPI()
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let store = LedgerEntriesStore(pageSize: 2)
        let query = LedgerEntriesQuery(bills: LedgerBillQuery())
        serve()
        await store.reload(api: api, query: query)
        XCTAssertEqual(store.first?.summary.expenseCents, 10_000)
        XCTAssertEqual(store.items.map(\.kind), [.salary, .refund])
        serve(revision: "changed")
        await store.next(api: api, query: query)
        XCTAssertEqual(store.error, LedgerDataError.changedPage.localizedDescription)
        XCTAssertEqual(store.items.count, 2)
        await store.reload(api: api, query: query)
        await store.next(api: api, query: query)
        await store.next(api: api, query: query)
        XCTAssertEqual(store.items.map(\.kind), [.salary, .refund, .transfer, .expense, .expense])
        XCTAssertFalse(store.hasMore)
        XCTAssertNil(store.error)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testUnsupportedReportFiltersNeverSubstituteAnotherScope() async throws {
        let api = try makeAPI()
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let store = LedgerEntriesStore(pageSize: 2)
        serve()
        await store.reload(api: api, query: LedgerEntriesQuery(bills: LedgerBillQuery()))
        XCTAssertEqual(store.items.count, 2)
        serve(status: 400)
        for filter in [LedgerEntriesQuery.Filter.netConsumption, .standaloneIncome, .categorizedIncome,
                       .incomeExcludingRefunds, .fixedExpense] {
            await store.reload(api: api, query: LedgerEntriesQuery(bills: LedgerBillQuery(), filter: filter))
            XCTAssertTrue(store.items.isEmpty)
            XCTAssertNil(store.first)
            XCTAssertTrue(store.error?.contains("服务端版本") == true)
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testSessionChangeClearsDataAndOldServerNeverPretendsToBeEmpty() async throws {
        let api = try makeAPI()
        let other = try makeAPI()
        defer { api.invalidate(); other.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let store = LedgerEntriesStore(pageSize: 2)
        let query = LedgerEntriesQuery(bills: LedgerBillQuery())
        serve()
        await store.reload(api: api, query: query)
        XCTAssertEqual(store.items.count, 2)
        serve(status: 404)
        await store.next(api: other, query: query)
        XCTAssertNil(store.error)
        await store.reload(api: other, query: query, force: false)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.first)
        XCTAssertTrue(store.metadata.accounts.isEmpty)
        XCTAssertTrue(store.error?.contains("升级服务端") == true)
        XCTAssertEqual(other.ledgerRevision, 0)
    }

    @MainActor func testRefreshFailureMayKeepOnlyTheSameScopeAndRevision() async throws {
        let api = try makeAPI()
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let store = LedgerEntriesStore(pageSize: 2)
        let query = LedgerEntriesQuery(bills: LedgerBillQuery())
        serve()
        await store.reload(api: api, query: query)
        CoreMockURLProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        await store.reload(api: api, query: query)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertNotNil(store.error)
        api.notifyLedgerChanged()
        await store.reload(api: api, query: query, force: false)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.first)
        XCTAssertNotNil(store.error)
    }
}
