import Foundation
import XCTest
@testable import Jizhang

final class LedgerRecurringEditingTests: XCTestCase {
    private let category = LedgerCategory(id: "fixture-expense", name: "餐饮", type: 0, parentId: nil, icon: "fork.knife", color: 0, isBuiltin: false)
    private let account = LedgerAccount(id: "fixture-account", name: "现金", type: 0, initialBalanceCents: 0, isBuiltin: false, disabled: false)

    private func draft() -> LedgerRecurringDraft {
        var draft = LedgerRecurringDraft()
        draft.name = "  每月开销  "
        draft.amount = "10.25"
        draft.categoryID = category.id; draft.accountID = account.id
        draft.anchor = Date(timeIntervalSince1970: 1_798_732_800)
        return draft
    }

    func testRuleBodyPreservesIntegerCentsAndRequiresExplicitSave() throws {
        let draft = draft()
        let body = try draft.body(categories: [category], accounts: [account])
        XCTAssertEqual(body["name"], .string("每月开销"))
        XCTAssertEqual(body["amountCents"], .integer(1025))
        XCTAssertEqual(body["anchorDate"], .integer(1_798_732_800_000))
        XCTAssertEqual(body["frequency"], .string("monthly"))
        XCTAssertEqual(body["transactionId"], .null)
    }

    func testDisabledAccountsMissingReferencesAndChangedDirectionsRequireReselection() {
        var draft = draft()
        var disabled = account; disabled.disabled = true
        XCTAssertThrowsError(try draft.body(categories: [category], accounts: [disabled]))
        XCTAssertThrowsError(try draft.body(categories: [], accounts: [account]))
        draft.type = .income
        XCTAssertThrowsError(try draft.body(categories: [category], accounts: [account]))
    }

    func testRuleValidationRejectsInvalidAmountsAndNames() {
        var draft = draft()
        for amount in ["0", "-1", "1.005", "90071992547409.92"] {
            draft.amount = amount
            XCTAssertThrowsError(try draft.body(categories: [category], accounts: [account]))
        }
        draft.amount = "1"
        draft.name = String(repeating: "账", count: 61)
        XCTAssertThrowsError(try draft.body(categories: [category], accounts: [account]))
        draft.name = "  "
        XCTAssertThrowsError(try draft.body(categories: [category], accounts: [account]))
    }
}
