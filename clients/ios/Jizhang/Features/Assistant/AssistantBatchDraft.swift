import Foundation

/// Only selected ordinary transactions participate in the next preview. The server
/// recalculates duplicates and totals after each revision, including account changes.
struct AssistantBatchDraft {
    struct Item: Identifiable {
        let id: Int
        let original: JSONValue
        var included = true
        var duplicateHint: String?
        var type: Int64
        var amount: String
        var date: Int64?
        var account: String
        var category: String
        var note: String
        var tags: [String]
        var purpose: LedgerPurpose?

        init(id: Int, source: JSONValue) {
            self.id = id
            original = source
            type = source["type"].intValue ?? -1
            amount = source["amountCents"].intValue.map(LedgerTransactionDraft.amountText) ?? ""
            account = source["accountId"].stringValue ?? ""
            category = source["categoryId"].stringValue ?? ""
            date = source["date"].intValue
            note = source["note"].stringValue ?? ""
            tags = source["tags"].arrayValue?.compactMap(\.stringValue) ?? []
            purpose = source["fundPurpose"].stringValue.flatMap(LedgerPurpose.init(rawValue:))
        }

        var cents: Int64? { try? LedgerTransactionDraft.cents(amount) }
        var kind: String { type == 0 ? "支出" : type == 1 ? "收入" : "待选收支" }

        mutating func selectType(_ next: Int64, choices: AssistantDraftChoices) {
            type = next
            if !choices.categoryMatches(category, type: next) { category = "" }
        }

        func issues(_ choices: AssistantDraftChoices) -> [String] {
            var issues: [String] = []
            if type != 0 && type != 1 { issues.append("收支类型") }
            if cents == nil { issues.append("金额") }
            if date == nil { issues.append("日期") }
            if !choices.accounts.contains(where: { $0.id == account }) { issues.append("账户") }
            if !choices.categoryMatches(category, type: type) { issues.append("分类") }
            if note.utf16.count > 200 { issues.append("备注过长") }
            if tags.count > 20 || tags.contains(where: { $0.utf16.count > 32 || $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                issues.append("标签")
            }
            return issues
        }

        var value: JSONValue {
            .object([
                "type": type < 0 ? .null : .integer(type), "amountCents": cents.map(JSONValue.integer) ?? .null,
                "date": date.map(JSONValue.integer) ?? .null, "accountId": account.isEmpty ? .null : .string(account),
                "categoryId": category.isEmpty ? .null : .string(category), "note": .string(note),
                "tags": .array(tags.map(JSONValue.string)), "fundPurpose": purpose.map { .string($0.rawValue) } ?? .null
            ])
        }

        var changedFields: [String] {
            let current = value
            return ["type", "amountCents", "categoryId", "accountId", "date", "note", "tags", "fundPurpose"]
                .filter { current[$0] != original[$0] }
        }
    }

    var rows: [Item] = []
    var selected: [Item] { rows.filter(\.included) }

    init() {}

    init(arguments: JSONValue) throws {
        guard let values = arguments["items"].arrayValue, (1...100).contains(values.count),
              values.allSatisfy({ $0.objectValue != nil && $0["isRefund"] == .null && $0["refundLinkedTxIds"] == .null }) else {
            throw AssistantProtocolError.invalidSnapshot
        }
        rows = values.enumerated().map { Item(id: $0.offset, source: $0.element) }
    }

    mutating func setAccount(_ account: String) {
        for index in rows.indices where rows[index].included { rows[index].account = account }
    }

    func arguments(choices: AssistantDraftChoices) -> JSONValue? {
        let items = selected
        guard !items.isEmpty, items.allSatisfy({ $0.issues(choices).isEmpty }) else { return nil }
        return .object(["items": .array(items.map(\.value))])
    }
}
