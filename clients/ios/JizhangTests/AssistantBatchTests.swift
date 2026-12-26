import XCTest
@testable import Jizhang

final class AssistantBatchTests: XCTestCase {
    private let day: Int64 = 1_793_894_400_000
    private var choices: AssistantDraftChoices {
        let accounts = ["cash", "wechat"].map { id in
            LedgerAccount(id: id, name: id, type: 0, initialBalanceCents: 0, isBuiltin: false)
        }
        let categories = ["food", "lunch", "income"].map { id in
            LedgerCategory(id: id, name: id, type: id == "income" ? 1 : 0, parentId: id == "lunch" ? "food" : nil,
                           icon: "", color: 0, isBuiltin: false)
        }
        return AssistantDraftChoices(accounts: accounts, categories: categories)
    }
    private var row: JSONValue {
        .object(["type": .integer(0), "accountId": .string("cash"), "categoryId": .string("lunch"),
                 "amountCents": .integer(1234), "date": .integer(day), "note": .string("午饭"),
                 "fundPurpose": .string("essentials"), "tags": .array([.string("餐饮")])])
    }

    private func preview(count: Int = 1, changes: [String: JSONValue] = [:]) -> JSONValue {
        var fields = row.objectValue ?? [:]
        fields["missing"] = .array([])
        fields["accountName"] = .string("现金")
        fields["categoryName"] = .string("午餐")
        fields["possibleDuplicate"] = .bool(false)
        fields["duplicateInBatch"] = .bool(false)
        fields["duplicateInLedger"] = .bool(false)
        fields.merge(changes) { _, new in new }
        return .object([
            "toolName": .string(AssistantBatchDraft.toolName), "affected": .object(["count": .integer(Int64(count))]),
            "values": .object(["expenseCents": .integer(1234), "incomeCents": .integer(0)]),
            "preview": .object(["rows": .array([.object(fields)]), "missing": .array([])])
        ])
    }

    func testIncompleteBatchPreviewCannotApproveUnseenOrInvalidTransactions() {
        XCTAssertFalse(AssistantDraftEditing.requiresCompletion(preview()))
        XCTAssertTrue(AssistantDraftEditing.requiresCompletion(preview(count: 2)))
        for change: [String: JSONValue] in [
            ["amountCents": .integer(0)], ["amountCents": .integer(9_007_199_254_740_992)],
            ["date": .integer(0)], ["categoryName": .null], ["accountName": .string("")],
            ["isRefund": .bool(true)], ["refundLinkedTxIds": .array([.string("original")])],
            ["possibleDuplicate": .null], ["duplicateInLedger": .bool(true)]
        ] {
            XCTAssertTrue(AssistantDraftEditing.requiresCompletion(preview(changes: change)), "\(change)")
        }
    }

    func testDuplicateHintsRequireMatchingPreviewAndEditableArguments() throws {
        let arguments = JSONValue.object(["items": .array([row])])
        let card = preview(changes: ["possibleDuplicate": .bool(true), "duplicateInLedger": .bool(true)])
        XCTAssertFalse(AssistantDraftEditing.requiresCompletion(card))
        let draft = try AssistantBatchDraft(arguments: arguments, preview: card)
        XCTAssertEqual(draft.rows.first?.duplicateHint, "与账本中的记录疑似重复")
        XCTAssertEqual(draft.arguments(choices: choices), arguments)
        XCTAssertThrowsError(try AssistantBatchDraft(arguments: arguments, preview: preview(changes: ["accountId": .string("wechat")])))
        XCTAssertThrowsError(try AssistantBatchDraft(arguments: arguments, preview: preview(changes: ["amountCents": .integer(500)])))
        XCTAssertThrowsError(try AssistantBatchDraft(arguments: arguments, preview: preview(count: 2)))
    }

    func testSelectedRowsKeepOrderAndExplicitFieldsWhenChangingAccounts() throws {
        var draft = try AssistantBatchDraft(arguments: .object(["items": .array([row, row, row])]))
        XCTAssertTrue(draft.rows[0].changedFields.isEmpty)
        draft.rows[1].included = false
        draft.setAccount("wechat")
        draft.rows[2].amount = "25.5"
        XCTAssertEqual(draft.rows[1].account, "cash")
        XCTAssertEqual(draft.rows[2].changedFields, ["amountCents", "accountId"])
        let body = try XCTUnwrap(draft.arguments(choices: choices))
        let items = try XCTUnwrap(body["items"].arrayValue)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map { $0["amountCents"] }, [.integer(1234), .integer(2550)])
        XCTAssertTrue(items.allSatisfy { $0["accountId"] == .string("wechat") && $0["date"] == .integer(day) })
        XCTAssertEqual(items[0]["fundPurpose"], .string("essentials"))
        XCTAssertEqual(items[0]["tags"], row["tags"])
        XCTAssertEqual(try AssistantBatchDraft(arguments: body).arguments(choices: choices), body)
    }

    func testMissingDatesAmountsAndWrongCategoriesRequireExplicitEditsOrDeselection() throws {
        var draft = try AssistantBatchDraft(arguments: .object(["items": .array([row, .object(["note": .string("待核对")])])]))
        XCTAssertNil(draft.arguments(choices: choices))
        XCTAssertNil(draft.rows[1].date)
        draft.rows[1].included = false
        XCTAssertNotNil(draft.arguments(choices: choices))
        draft.rows[0].category = "food"
        XCTAssertNil(draft.arguments(choices: choices))
        draft.rows[0].selectType(1, choices: choices)
        XCTAssertEqual(draft.rows[0].category, "")
        draft.rows[0].category = "income"
        draft.rows[0].amount = "0.001"
        XCTAssertNil(draft.arguments(choices: choices))
        draft.rows[0].amount = "0.01"
        XCTAssertNotNil(draft.arguments(choices: choices))
        draft.rows[0].included = false
        XCTAssertNil(draft.arguments(choices: choices))
    }

    func testTagEditsOnlyAffectTheirRowAndRespectPreviewLimits() throws {
        var draft = try AssistantBatchDraft(arguments: .object(["items": .array([row, row])]))
        let text = LedgerBillTagSelection.toggling("出差", in: "餐饮, 午餐")
        draft.rows[0].tags = LedgerBillTagSelection.names(in: text)
        XCTAssertEqual(draft.rows[0].changedFields, ["tags"])
        let items = try XCTUnwrap(draft.arguments(choices: choices)?["items"].arrayValue)
        XCTAssertEqual(items[0]["tags"], .array([.string("餐饮"), .string("午餐"), .string("出差")]))
        XCTAssertEqual(items[1]["tags"], row["tags"])

        draft.rows[0].tags = [String(repeating: "长", count: 33)]
        XCTAssertNil(draft.arguments(choices: choices))
        draft.rows[0].tags = (1...21).map { "标签\($0)" }
        XCTAssertNil(draft.arguments(choices: choices))
        draft.rows[0].tags = []
        XCTAssertEqual(draft.arguments(choices: choices)?["items"].arrayValue?.first?["tags"], .array([]))
    }

    func testRejectsUnknownBatchSizeAndLinkedRefunds() {
        for items: [JSONValue] in [[], Array(repeating: row, count: 101), [.object(["isRefund": .bool(true)])],
                                   [.object(["refundLinkedTxIds": .array([.string("source")])])]] {
            XCTAssertThrowsError(try AssistantBatchDraft(arguments: .object(["items": .array(items)])))
        }
    }
}
