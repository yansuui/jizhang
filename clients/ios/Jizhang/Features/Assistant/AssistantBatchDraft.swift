import Foundation

/// Only selected ordinary transactions participate in the next preview. The server
/// recalculates duplicates and totals after each revision, including account changes.
struct AssistantBatchDraft {
    static let toolName = "transaction.batch-create"
    private static let sizeRange = 1...100
    private static let itemFields = ["type", "amountCents", "categoryId", "accountId", "date", "note", "tags", "fundPurpose"]

    static func isBatch(_ card: JSONValue) -> Bool {
        card["toolName"].stringValue == toolName
    }

    private static func isOrdinaryRow(_ row: JSONValue) -> Bool {
        row.objectValue != nil && row["isRefund"] == .null && row["refundLinkedTxIds"] == .null
    }

    /// A partial preview cannot be used to approve a larger write.
    static func previewRows(in card: JSONValue) -> [JSONValue]? {
        guard isBatch(card), let rows = card["preview"]["rows"].arrayValue, sizeRange.contains(rows.count),
              card["affected"]["count"].intValue == Int64(rows.count) else { return nil }
        for row in rows {
            guard isOrdinaryRow(row), let inBatch = row["duplicateInBatch"].boolValue,
                  let inLedger = row["duplicateInLedger"].boolValue,
                  row["possibleDuplicate"].boolValue == (inBatch || inLedger) else { return nil }
        }
        return rows
    }

    static func requiresCompletion(_ card: JSONValue) -> Bool {
        guard let rows = previewRows(in: card), card["preview"]["missing"].arrayValue?.isEmpty == true,
              let expense = card["values"]["expenseCents"].intValue, let income = card["values"]["incomeCents"].intValue,
              (0...LedgerDaySummaryPage.maximumCents).contains(expense),
              (0...LedgerDaySummaryPage.maximumCents).contains(income) else { return true }
        return rows.contains { row in
            let type = row["type"].intValue
            return row["missing"].arrayValue?.isEmpty != true || (type != 0 && type != 1) ||
                !(1...LedgerDaySummaryPage.maximumCents).contains(row["amountCents"].intValue ?? 0) ||
                (row["date"].intValue ?? 0) <= 0 ||
                ["accountId", "categoryId", "accountName", "categoryName"].contains {
                    row[$0].stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
                }
        }
    }

    static func duplicateHint(_ row: JSONValue) -> String? {
        guard row["possibleDuplicate"].boolValue == true else { return nil }
        let inLedger = row["duplicateInLedger"].boolValue == true
        let inBatch = row["duplicateInBatch"].boolValue == true
        if inLedger && inBatch { return "与本组及账本中的记录疑似重复" }
        return inLedger ? "与账本中的记录疑似重复" : "本组内疑似重复"
    }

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
            return AssistantBatchDraft.itemFields.filter { current[$0] != original[$0] }
        }
    }

    var rows: [Item] = []
    var selected: [Item] { rows.filter(\.included) }

    init() {}

    init(arguments: JSONValue, preview: JSONValue? = nil) throws {
        guard let values = arguments["items"].arrayValue, Self.sizeRange.contains(values.count),
              values.allSatisfy(Self.isOrdinaryRow) else {
            throw AssistantProtocolError.invalidSnapshot
        }
        rows = values.enumerated().map { Item(id: $0.offset, source: $0.element) }
        // Duplicate hints belong to the exact row shown, even if two rows have the same amount.
        if let preview {
            guard let shown = Self.previewRows(in: preview), shown.count == values.count else {
                throw AssistantProtocolError.invalidSnapshot
            }
            for index in values.indices {
                guard Self.itemFields.allSatisfy({ values[index][$0] == shown[index][$0] }) else {
                    throw AssistantProtocolError.invalidSnapshot
                }
                rows[index].duplicateHint = Self.duplicateHint(shown[index])
            }
        }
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
