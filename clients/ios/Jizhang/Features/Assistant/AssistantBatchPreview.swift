import SwiftUI

struct AssistantBatchPreview: View {
    let card: JSONValue
    var compact = false
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }
    private var rows: [JSONValue] { card["preview"]["rows"].arrayValue ?? [] }

    static func hasDuplicates(_ card: JSONValue) -> Bool {
        card["toolName"].stringValue == "transaction.batch-create" &&
            card["preview"]["rows"].arrayValue?.contains { $0["possibleDuplicate"].boolValue == true } == true
    }

    static func duplicateHint(_ row: JSONValue) -> String? {
        guard row["possibleDuplicate"].boolValue == true else { return nil }
        let inLedger = row["duplicateInLedger"].boolValue == true
        let inBatch = row["duplicateInBatch"].boolValue == true
        if inLedger && inBatch { return "与本组及账本中的记录疑似重复" }
        return inLedger ? "与账本中的记录疑似重复" : "本组内疑似重复"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let expense = card["values"]["expenseCents"].intValue, let income = card["values"]["incomeCents"].intValue {
                if expense > 0 { AssistantMoneyText(text: "支出 " + LedgerFormat.money(expense), font: .headline, color: palette.expenseTint) }
                if income > 0 { AssistantMoneyText(text: "收入 " + LedgerFormat.money(income), font: .headline, color: palette.incomeTint) }
            } else {
                Text("请先补齐收支类型和金额，再查看合计。").font(.subheadline)
            }
            ForEach(Array(rows.prefix(compact ? 3 : rows.count).enumerated()), id: \.offset) { index, row in
                Divider()
                info(row, index: index)
            }
            if compact && rows.count > 3 {
                Text("另有 \(rows.count - 3) 笔，请打开草案逐笔核对。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func info(_ row: JSONValue, index: Int) -> some View {
        let type = row["type"].intValue
        let kind = type == 0 ? "支出" : type == 1 ? "收入" : "待选收支"
        let note = row["note"].stringValue ?? ""
        let detail = [row["categoryName"].stringValue, row["accountName"].stringValue,
                      row["date"].intValue.map { LedgerFormat.date($0) }].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 5) {
            Text("\(index + 1). " + (note.isEmpty ? kind : note)).font(.subheadline.weight(.semibold))
            if let amount = row["amountCents"].intValue {
                AssistantMoneyText(text: kind + " " + LedgerFormat.money(amount), font: .subheadline,
                                   color: type == 0 ? palette.expenseTint : type == 1 ? palette.incomeTint : .primary)
            }
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            if !compact {
                if let raw = row["fundPurpose"].stringValue, let purpose = LedgerPurpose(rawValue: raw) {
                    Label(purpose.title, systemImage: purpose.symbol).font(.caption)
                }
                if let tags = row["tags"].arrayValue?.compactMap(\.stringValue), !tags.isEmpty {
                    Text("标签 " + tags.joined(separator: "、")).font(.caption)
                }
            }
            if let missing = row["missing"].arrayValue?.compactMap(\.stringValue), !missing.isEmpty {
                Text("请补充" + missing.map(AssistantPreviewFormat.label).joined(separator: "、"))
                    .font(.caption).foregroundStyle(palette.warningTint)
            }
            if let hint = Self.duplicateHint(row) {
                Label(hint, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(palette.warningTint)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
