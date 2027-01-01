import Foundation
import XCTest
@testable import Jizhang

private enum SpendingHealthFixture {
    static let month = "2000-02"
    static let full = """
    {"month":"2000-02","userId":"fixture","timeZone":"Asia/Shanghai","calculatedAt":951840000000,
     "basis":"current-ledger-current-scope","liabilitiesComplete":false,"points":[
       {"month":"2000-01","from":946656000000,"to":949334400000,"closed":true,"activeDays":2,
        "incomeCents":10000,"expenseCents":8000,"refundIncomeCents":500,"surplusCents":2000,"surplusBps":2000,
        "budget":{"limitCents":20000,"remainingCents":12000,"usageBps":4000},
        "liabilities":{"at":949334399999,"openingCents":6000,"closingCents":4000,"changeCents":-2000}},
       {"month":"2000-02","from":949334400000,"to":951840000000,"closed":true,"activeDays":3,
        "incomeCents":10000,"expenseCents":11000,"refundIncomeCents":0,"surplusCents":-1000,"surplusBps":-1000,
        "surplusChangeBps":-3000,"budgetChangeBps":7000,
        "budget":{"limitCents":10000,"remainingCents":-1000,"usageBps":11000},
        "liabilities":{"at":951839999999,"openingCents":4000,"closingCents":5000,"changeCents":1000}}]}
    """
    static let empty = """
    {"month":"2000-01","userId":"fixture","timeZone":"Asia/Shanghai","calculatedAt":949334400000,
     "basis":"current-ledger-current-scope","liabilitiesComplete":true,"points":[
       {"month":"2000-01","from":946656000000,"to":949334400000,"closed":true,"activeDays":0,
        "incomeCents":0,"expenseCents":0,"refundIncomeCents":0,"surplusCents":0,"surplusBps":null,
        "budget":null,"liabilities":null}]}
    """

    static func decode(_ json: String = full, key: String = month) throws -> LedgerSpendingHealth {
        let value = try JSONDecoder().decode(LedgerSpendingHealth.self, from: Data(json.utf8))
        try value.validate(month: key, user: "fixture")
        return value
    }
}

final class LedgerSpendingHealthTests: XCTestCase {
    private typealias F = SpendingHealthFixture

    func testRatesAndSourcesUseSameMonthAndAllAccounts() throws {
        let value = try F.decode()
        let point = try XCTUnwrap(value.points.last)
        XCTAssertEqual(point.surplusLabel, "-10%")
        XCTAssertEqual(point.budgetLabel, "110%")
        XCTAssertEqual(point.bills, LedgerBillQuery(from: 949334400000, to: 951840000000))
        XCTAssertEqual(point.history, LedgerNetAssetHistoryFilter(months: 1, endMonth: F.month))
        XCTAssertEqual(point.liabilities?.changeCents, 1000)
        XCTAssertEqual(point.budgetChangeBps, 7000)
        XCTAssertFalse(value.liabilitiesComplete)
    }

    func testMissingAndZeroBudgetsAreDistinct() throws {
        let empty = try F.decode(F.empty, key: "2000-01")
        XCTAssertEqual(empty.points.first?.budgetLabel, "未设预算")
        XCTAssertEqual(empty.points.first?.surplusLabel, "暂无收支")
        XCTAssertNil(empty.points.first?.liabilities)
        let zero = F.empty.replacingOccurrences(of: #""budget":null"#,
            with: #""budget":{"limitCents":0,"remainingCents":0,"usageBps":null}"#)
        XCTAssertEqual(try F.decode(zero, key: "2000-01").points.first?.budgetLabel, "零元预算")
    }

    func testRejectsChangedLedgerScopeInvalidMonthOrInconsistentEvidence() throws {
        XCTAssertThrowsError(try F.decode(key: "2000-03"))
        for (original, bad) in [("fixture","other"), ("Asia/Shanghai","UTC"), ("2000-01","2000-02"),
                                ("951839999999","951840000000"), ("946656000000","946656000001"),
                                ("-3000","3000"), ("7000","7001"), ("12000","11999"),
                                (#""activeDays":3"#,#""activeDays":1"#), ("11000","10999"),
                                (#""openingCents":4000"#,#""openingCents":6000"#),
                                (#""incomeCents":10000"#,#""incomeCents":-9223372036854775808"#),
                                (#""usageBps":4000"#,#""usageBps":3999"#), ("false","true")] {
            XCTAssertThrowsError(try F.decode(F.full.replacingOccurrences(of: original, with: bad)), original)
        }
    }

    func testLargeValuesUseExactRatiosAndUnsafeRatiosRemainUnavailable() throws {
        let json = F.empty.replacingOccurrences(of: #""activeDays":0"#, with: #""activeDays":2"#)
            .replacingOccurrences(of: #""expenseCents":0"#, with: #""expenseCents":9007199254740990"#)
            .replacingOccurrences(of: #""incomeCents":0"#, with: #""incomeCents":1"#)
            .replacingOccurrences(of: #""surplusCents":0"#, with: #""surplusCents":-9007199254740989"#)
            .replacingOccurrences(of: #""budget":null"#,
                with: #""budget":{"limitCents":9007199254740991,"remainingCents":1,"usageBps":9999}"#)
        let point = try XCTUnwrap(F.decode(json, key: "2000-01").points.first)
        XCTAssertEqual(point.budgetLabel, "99.99%")
        XCTAssertEqual(point.surplusLabel, "比例超出范围")
    }
}

final class LedgerSpendingHealthStoreTests: LedgerBillTestCase {
    private typealias F = SpendingHealthFixture
    private let suite = "fixture-health-" + UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try super.tearDownWithError()
    }

    @MainActor func testOffByDefaultStopsReadsAndRemembersOnlyThisServerAndAccount() async throws {
        let api = try api()
        defer { api.invalidate() }
        let scope = api.baseURL.absoluteString + "|fixture"
        let store = LedgerSpendingHealthStore(api: api, scope: scope, defaults: defaults)
        var calls = 0
        CoreMockURLProtocol.setHandler { request in
            XCTAssertEqual(request.url?.path, "/api/v1/stats/spending-health")
            XCTAssertEqual(request.url?.query, "month=2000-02")
            XCTAssertEqual(request.httpMethod, "GET")
            calls += 1
            return try Self.respond(request, F.full)
        }
        XCTAssertFalse(store.enabled)
        await store.load(month: F.month)
        XCTAssertEqual(calls, 0)
        store.setEnabled(true)
        await store.load(month: F.month)
        XCTAssertNotNil(store.visible(month: F.month))
        XCTAssertNil(store.visible(month: "2000-01"))
        XCTAssertTrue(LedgerSpendingHealthStore(api: api, scope: scope, defaults: defaults).enabled)
        XCTAssertFalse(LedgerSpendingHealthStore(api: api, scope: scope + "-other", defaults: defaults).enabled)
        XCTAssertFalse(LedgerSpendingHealthStore(api: api, scope: "http://localhost|fixture", defaults: defaults).enabled)
        store.setEnabled(false)
        XCTAssertNil(store.visible(month: F.month))
        let reopened = LedgerSpendingHealthStore(api: api, scope: scope, defaults: defaults)
        XCTAssertFalse(reopened.enabled)
        await reopened.load(month: F.month)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor func testPrivacyClearsLoadedDataAndSuppressesRefreshWithoutChangingTheSwitch() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerSpendingHealthStore(api: api, scope: api.baseURL.absoluteString + "|fixture", defaults: defaults)
        var calls = 0
        CoreMockURLProtocol.setHandler { request in
            calls += 1
            return try Self.respond(request, F.full)
        }
        store.setEnabled(true)
        await store.load(month: F.month, hidden: true)
        XCTAssertEqual(calls, 0)
        await store.load(month: F.month)
        XCTAssertNotNil(store.visible(month: F.month))
        await store.load(month: F.month, hidden: true)
        XCTAssertNil(store.visible(month: F.month))
        XCTAssertTrue(store.enabled)
        XCTAssertEqual(calls, 1)
        await store.load(month: F.month)
        XCTAssertEqual(calls, 2)
        XCTAssertNotNil(store.visible(month: F.month))
    }

    @MainActor func testLedgerRevisionMismatchWrongUserOfflineAndOldServerHideStaleFacts() async throws {
        let api = try api()
        defer { api.invalidate() }
        let scope = api.baseURL.absoluteString + "|fixture"
        let store = LedgerSpendingHealthStore(api: api, scope: scope, defaults: defaults)
        store.setEnabled(true)
        var count = 0
        CoreMockURLProtocol.setHandler { request in
            count += 1
            switch count {
            case 2: return try Self.respond(request, F.full.replacingOccurrences(of: "fixture", with: "other"))
            case 3: throw URLError(.notConnectedToInternet)
            case 4: return try Self.respond(request, "{}", status: 404)
            default: return try Self.respond(request, F.full)
            }
        }
        await store.load(month: F.month)
        XCTAssertNotNil(store.visible(month: F.month))
        api.notifyLedgerChanged()
        XCTAssertNil(store.visible(month: F.month))
        for _ in 2...4 {
            await store.load(month: F.month)
            XCTAssertNotNil(store.error)
            XCTAssertNil(store.visible(month: F.month))
        }
        XCTAssertTrue(store.error?.contains("升级") == true)
        await store.load(month: F.month)
        XCTAssertNil(store.error)
        XCTAssertNotNil(store.visible(month: F.month))
        api.invalidate()
        XCTAssertNil(store.visible(month: F.month))
    }

    @MainActor func testDisableWhileLoadingDiscardsResponseEvenAfterEnablingAgain() async throws {
        let api = try api()
        defer { api.invalidate() }
        let store = LedgerSpendingHealthStore(api: api, scope: api.baseURL.absoluteString + "|fixture", defaults: defaults)
        store.setEnabled(true)
        let started = expectation(description: "已请求指标")
        let release = DispatchSemaphore(value: 0)
        CoreMockURLProtocol.setHandler { request in
            started.fulfill()
            guard release.wait(timeout: .now() + 3) == .success else { throw URLError(.timedOut) }
            return try Self.respond(request, F.full)
        }
        let pending = Task { await store.load(month: F.month) }
        await fulfillment(of: [started], timeout: 2)
        store.setEnabled(false)
        store.setEnabled(true)
        release.signal()
        await pending.value
        XCTAssertNil(store.visible(month: F.month))
        XCTAssertNil(store.error)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension LedgerSpendingHealthStoreTests {
    @MainActor func testSpendingHealthAt375PointsWithPrivacyAndLargeText() async throws {
        let api = try api()
        let scope = api.baseURL.absoluteString + "|fixture"
        let privacy = HomePrivacyStore.shared
        let previous = privacy.isBalanceHidden
        defer { privacy.isBalanceHidden = previous; api.invalidate() }
        for (name, enabled, hidden, dark, empty) in [
            ("health-off", false, false, false, false), ("health-375", true, false, false, false),
            ("health-large-dark", true, false, true, false), ("health-private", true, true, true, false),
            ("health-empty", true, false, false, true)
        ] {
            LedgerSpendingHealthStore(api: api, scope: scope, defaults: defaults).setEnabled(enabled)
            privacy.isBalanceHidden = hidden
            let ready = enabled && !hidden ? expectation(description: name) : nil
            CoreMockURLProtocol.setHandler { request in
                XCTAssertTrue(enabled && !hidden)
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/stats/spending-health")
                ready?.fulfill()
                return try Self.respond(request, empty ? F.empty : F.full)
            }
            try await captureJizhangPreview(name, ready: ready, appearance: dark ? .dark : .light,
                                            captureBottom: dark && !hidden) {
                LedgerSpendingHealthView(api: api, month: empty ? "2000-01" : F.month, scope: scope, defaults: defaults)
                    .environment(\.dynamicTypeSize, dark ? .accessibility1 : .large)
                    .environment(\.jizhangAccountScope, scope)
                    .environment(\.scenePhase, .active)
            }
        }
        XCTAssertEqual(api.ledgerRevision, 0)
    }
}
#endif
