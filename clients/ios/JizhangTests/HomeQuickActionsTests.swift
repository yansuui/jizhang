import Foundation
import XCTest
@testable import Jizhang

final class HomeQuickActionsTests: XCTestCase {
    func testSelectionNormalizesAndKeepsUserOrder() {
        XCTAssertEqual(HomeQuickAction.normalized([.items, .statistics, .items, .image, .record, .bills]), [.items, .statistics, .image, .record])
        XCTAssertEqual(HomeQuickAction.normalized([]), [])
    }

    func testPreferencesPersistReorderEmptySelectionAndResetForOneAccountOnly() throws {
        let suite = "home-actions-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = URL(string: "https://example.com")!
        let first = HomeQuickActionsPreferences(scope: HomeQuickActionsPreferences.scope(server: server, userID: "fixture-user-a"), defaults: defaults)
        let second = HomeQuickActionsPreferences(scope: HomeQuickActionsPreferences.scope(server: server, userID: "fixture-user-b"), defaults: defaults)
        XCTAssertEqual(first.load(), HomeQuickAction.defaults)
        first.save([.items, .statistics])
        XCTAssertEqual(first.load(), [.items, .statistics])
        XCTAssertEqual(second.load(), HomeQuickAction.defaults)
        first.save([])
        XCTAssertEqual(first.load(), [])
        first.save(HomeQuickAction.defaults)
        XCTAssertEqual(first.load(), HomeQuickAction.defaults)
    }

    func testUnknownIdentityNeverPersistsAndServersStaySeparate() throws {
        let suite = "home-actions-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let unknown = HomeQuickActionsPreferences(scope: nil, defaults: defaults)
        unknown.save([.items])
        XCTAssertEqual(unknown.load(), HomeQuickAction.defaults)
        XCTAssertNil(HomeQuickActionsPreferences.scope(server: URL(string: "http://localhost")!, userID: nil))
        XCTAssertNotEqual(HomeQuickActionsPreferences.scope(server: URL(string: "https://example.com")!, userID: "fixture-user"),
                          HomeQuickActionsPreferences.scope(server: URL(string: "http://localhost")!, userID: "fixture-user"))
    }

    func testBudgetReminderDismissalIsBoundedAndAccountScoped() throws {
        let suite = "budget-reminder-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = MonthlyBudgetReminders(scope: "fixture-user-a", defaults: defaults)
        let second = MonthlyBudgetReminders(scope: "fixture-user-b", defaults: defaults)
        first.dismiss("2026-09:1:total:80")
        first.dismiss("2026-09:1:total:80")
        XCTAssertEqual(first.dismissed().count, 1)
        XCTAssertTrue(second.dismissed().isEmpty)
        for index in 0..<210 { first.dismiss("fixture-reminder-\(index)") }
        XCTAssertEqual(first.dismissed().count, 200)
    }

    func testBudgetMonthsUseBeijingAndCrossYearBoundaries() {
        XCTAssertEqual(MonthlyBudgetSnapshot.month(at: Date(timeIntervalSince1970: 1_798_732_800)), "2027-01")
        XCTAssertEqual(MonthlyBudgetSnapshot.shifted("2026-12", by: 1), "2027-01")
        XCTAssertEqual(MonthlyBudgetSnapshot.shifted("2028-03", by: -1), "2028-02")
    }
}
