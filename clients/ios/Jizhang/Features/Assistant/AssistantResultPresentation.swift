import SwiftUI

/// Exact integer-cent labels can wrap at thousands groups; financial facts are never abbreviated.
struct AssistantMoneyText: View {
    let text: String
    var font: Font = .body
    var color: Color = .primary
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text).font(font).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: true)
            Text(text.replacingOccurrences(of: ",", with: ",\u{200B}"))
                .font(font).monospacedDigit().minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// Turns an assistant tool result into the facts a person reads.
///
/// Tool payloads are transport data: they carry UUIDs, enum ids and revision
/// counters. The conversation may keep those facts, but the visible card must
/// answer "what did the assistant do" in the same words the rest of the ledger
/// uses. The raw object is never the primary presentation.
enum AssistantResultPresentation {
    static let rowKeys = ["items", "rows", "entries", "transactions", "records"]
    static let structuralKeys: Set<String> = Set(rowKeys).union(["nativeAction", "transaction"])
    static let pagingKeys: Set<String> = ["total", "offset", "limit", "hasMore", "nextOffset", "pageReducedForDisplay"]

    /// A single written/read bill. A full `LedgerTransaction` decode keeps the
    /// display on the shared field semantics instead of re-implementing cents,
    /// refund and purpose rules in the assistant.
    static func transaction(from data: JSONValue) -> LedgerTransaction? {
        guard data["transaction"].objectValue != nil else { return nil }
        return try? data["transaction"].decode(LedgerTransaction.self)
    }

    /// A page of bills. Only a complete decode is used; a mixed page falls back
    /// to the generic labelled rows so an unknown row shape is never hidden.
    static func transactions(from data: JSONValue) -> [LedgerTransaction]? {
        for key in rowKeys {
            guard let rows = data[key].arrayValue, !rows.isEmpty else { continue }
            let decoded = rows.compactMap { try? $0.decode(LedgerTransaction.self) }
            return decoded.count == rows.count ? decoded : nil
        }
        return nil
    }

    /// A result that only reports an identifier/flag has no card of its own.
    /// The server summary already says what happened.
    static func isTrivial(_ data: JSONValue) -> Bool {
        let ignored: Set<String> = ["version", "toolName", "id", "deleted", "completed", "checkedAt", "actionId", "transactionId"]
        return Set((data.objectValue ?? [:]).keys).subtracting(ignored).isEmpty
    }

    /// One known domain object behind a wrapper key (`category`, `transfer`, …).
    /// Rendering its fields directly avoids a pointless "展开分类" step.
    static func primaryObject(from data: JSONValue) -> JSONValue? {
        let containers: Set<String> = ["transfer", "category", "account", "item", "salary", "goal", "rule", "budget",
            "record", "settings", "funds", "plan"]
        guard let object = data.objectValue else { return nil }
        let present = object.keys.filter { containers.contains($0) && object[$0]?.objectValue != nil }
        guard present.count == 1, let key = present.first else { return nil }
        let others = object.keys.filter { $0 != key }
        guard others.allSatisfy({ structuralKeys.contains($0) || pagingKeys.contains($0) || object[$0]?.stringValue != nil }) else { return nil }
        return object[key]
    }

    /// Top-level facts worth reading next to a result, without the page envelope.
    static func facts(_ data: JSONValue, excluding: Set<String> = []) -> JSONValue {
        guard let object = data.objectValue else { return .object([:]) }
        var output: [String: JSONValue] = [:]
        for (key, value) in object where !structuralKeys.contains(key) && !pagingKeys.contains(key) && !excluding.contains(key) {
            output[key] = value
        }
        return .object(output)
    }

    static func hasFacts(_ value: JSONValue) -> Bool {
        guard let object = value.objectValue else { return false }
        return object.contains { !AssistantPreviewFormat.isInternal($0.key) }
    }
}

private struct AssistantLedgerMetadataKey: EnvironmentKey {
    static let defaultValue: LedgerMetadata? = nil
}

extension EnvironmentValues {
    /// Read metadata is resolved once per assistant store, not fetched per card.
    var assistantLedgerMetadata: LedgerMetadata? {
        get { self[AssistantLedgerMetadataKey.self] }
        set { self[AssistantLedgerMetadataKey.self] = newValue }
    }
}

/// The compact receipt used for one written/updated bill.
///
/// The card face answers only "how much, and for what": amount, the note or
/// category someone recognises, and the four-purpose label. Type, account, bill
/// date, tags and refund evidence stay one tap away in 更多信息 instead of
/// competing with the amount, because a confirmed write is read in a glance.
struct AssistantTransactionReceipt: View {
    let transaction: LedgerTransaction
    let metadata: LedgerMetadata?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    private var category: String { metadata?.categoryName(transaction.categoryId) ?? "分类未知" }
    private var account: String { metadata?.accountName(transaction.accountId) ?? "账户未知" }
    private var title: String { transaction.note.isEmpty ? category : transaction.note }
    private var purpose: String { transaction.fundPurpose?.title ?? "未设置" }
    private var amount: String { transaction.sign + LedgerFormat.money(transaction.amountCents) }
    private var symbol: String {
        guard let metadata else {
            return transaction.isRefund ? "arrow.uturn.backward" : (transaction.type == .income ? "arrow.down.left" : "arrow.up.right")
        }
        return LedgerCategoryVisuals.symbol(for: transaction, metadata: metadata)
    }
    private var tint: Color { transaction.type == .income ? palette.incomeTint : palette.expenseTint }
    private var symbolTint: Color {
        guard let metadata else { return tint }
        return LedgerCategoryVisuals.color(for: transaction, metadata: metadata, palette: palette)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summary
            details
        }
        .padding(12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.cardBorder, lineWidth: 0.75))
        .accessibilityElement(children: .contain)
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.readableTint(symbolTint, on: symbolTint.opacity(0.10), minimumContrast: 4.5)).frame(width: 32, height: 32)
                .background(symbolTint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(purposeLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                AssistantMoneyText(text: amount, font: .headline, color: tint)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(transaction.kindTitle)，\(title)，\(category)，资金用途 \(purpose)，\(amount)")
    }

    /// When the note is empty the category already is the title, so repeating it
    /// would only make the card longer.
    private var purposeLine: String {
        transaction.note.isEmpty ? "资金用途 " + purpose : category + " · 资金用途 " + purpose
    }

    private var details: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) { detailRows }.padding(.top, 8)
        } label: {
            Text("更多信息").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var detailRows: some View {
        detailRow(AssistantPreviewFormat.label("type"), transaction.kindTitle)
        detailRow(AssistantPreviewFormat.label("accountId"), account)
        detailRow(AssistantPreviewFormat.label("date"), LedgerFormat.date(transaction.date))
        if !transaction.tags.isEmpty {
            detailRow(AssistantPreviewFormat.label("tags"), transaction.tags.joined(separator: "、"))
        }
        if let refund = transaction.refundSummary, refund.refundCount > 0 {
            detailRow("退款", "已关联 \(refund.refundCount) 笔，共 \(LedgerFormat.money(refund.totalRefundCents))")
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).multilineTextAlignment(.trailing)
        }.font(.caption)
    }
}

/// One line in a paged bill result. The receipt is too tall to repeat 30 times;
/// note, category, account, date and amount are enough to recognise a row.
struct AssistantTransactionLine: View {
    let transaction: LedgerTransaction
    let metadata: LedgerMetadata?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    private var category: String { metadata?.categoryName(transaction.categoryId) ?? "分类未知" }
    private var account: String { metadata?.accountName(transaction.accountId) ?? "账户未知" }
    private var symbol: String {
        guard let metadata else {
            return transaction.isRefund ? "arrow.uturn.backward" : (transaction.type == .income ? "arrow.down.left" : "arrow.up.right")
        }
        return LedgerCategoryVisuals.symbol(for: transaction, metadata: metadata)
    }
    private var tint: Color { transaction.type == .income ? palette.incomeTint : palette.expenseTint }
    private var symbolTint: Color {
        guard let metadata else { return tint }
        return LedgerCategoryVisuals.color(for: transaction, metadata: metadata, palette: palette)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.readableTint(symbolTint, on: symbolTint.opacity(0.10), minimumContrast: 4.5)).frame(width: 28, height: 28)
                .background(symbolTint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(transaction.note.isEmpty ? category : transaction.note)
                    .font(.subheadline.weight(.medium)).lineLimit(2)
                Text([category, account, LedgerFormat.date(transaction.date)].joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                AssistantMoneyText(text: transaction.sign + LedgerFormat.money(transaction.amountCents), font: .subheadline.weight(.semibold), color: tint)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

/// Human summary of the read-only daily review tool result. The raw payload is an
/// envelope (`from`/`to`/`calculatedAt`, paginated groups); a person needs the day's
/// totals, the split behind them and the duplicates worth checking.
struct AssistantDailyReviewCard: View {
    let data: JSONValue
    let metadata: LedgerMetadata?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    private var totals: JSONValue { data["totals"] }
    private var categoryItems: [JSONValue] { data["categories"]["items"].arrayValue ?? [] }
    private var accountItems: [JSONValue] { data["accounts"]["items"].arrayValue ?? [] }
    private var issueItems: [JSONValue] { data["potentialIssues"]["items"].arrayValue ?? [] }
    private var issueTotal: Int64 { data["potentialIssues"]["total"].intValue ?? 0 }
    private var dayTitle: String {
        if let from = data["from"].intValue, from > 1_000_000_000_000 { return LedgerFormat.date(from) }
        return data["date"].stringValue ?? "每日复盘"
    }
    private var incomeCents: Int64 { totals["incomeCents"].intValue ?? 0 }
    private var expenseCents: Int64 { totals["expenseCents"].intValue ?? 0 }
    private var netCents: Int64 { totals["netCents"].intValue ?? 0 }
    private var salaryCents: Int64 { totals["salaryCents"].intValue ?? 0 }
    private var refundCents: Int64 { totals["refundIncomeCents"].intValue ?? 0 }
    private var transactionCount: Int64 { totals["transactionCount"].intValue ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sun.max.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5)).frame(width: 32, height: 32)
                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(dayTitle + " 每日复盘").font(.headline)
                    Text("只读 · 不修改账本").font(.caption).foregroundStyle(.secondary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    metric("收入", incomeCents, tint: palette.incomeTint).fixedSize(horizontal: true, vertical: true)
                    metric("支出", expenseCents, tint: palette.expenseTint).fixedSize(horizontal: true, vertical: true)
                    metric("结余", netCents, tint: netCents < 0 ? palette.warningTint : .primary).fixedSize(horizontal: true, vertical: true)
                }
                VStack(alignment: .leading, spacing: 10) {
                    metric("收入", incomeCents, tint: palette.incomeTint)
                    metric("支出", expenseCents, tint: palette.expenseTint)
                    metric("结余", netCents, tint: netCents < 0 ? palette.warningTint : .primary)
                }
            }
            Text(dayDetail).font(.caption).foregroundStyle(.secondary)
            if !categoryItems.isEmpty {
                Divider()
                sectionTitle("分类", total: data["categories"]["total"].intValue)
                ForEach(Array(categoryItems.prefix(5).enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item["categoryName"].stringValue ?? "未分类").font(.subheadline)
                        AssistantMoneyText(text: LedgerFormat.money(item["amountCents"].intValue ?? 0), font: .subheadline)
                    }
                }
                if categoryItems.count > 5 { moreText("还有 \(categoryItems.count - 5) 个分类，可在统计页查看") }
            }
            if !accountItems.isEmpty {
                Divider()
                sectionTitle("账户", total: data["accounts"]["total"].intValue)
                ForEach(Array(accountItems.prefix(5).enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(item["name"].stringValue ?? "账户").font(.subheadline).lineLimit(1)
                            Spacer(minLength: 6)
                            Text("\(item["count"].intValue ?? 0) 笔").font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(accountDetail(item)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if accountItems.count > 5 { moreText("还有 \(accountItems.count - 5) 个账户，可在统计页查看") }
            }
            Divider()
            issueSection
            if let note = data["note"].stringValue, !note.isEmpty {
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.cardBorder, lineWidth: 0.75))
        .accessibilityElement(children: .contain)
    }

    private var dayDetail: String {
        var parts: [String] = ["账单 \(transactionCount) 笔"]
        if salaryCents > 0 { parts.append("含工资 \(LedgerFormat.money(salaryCents))") }
        if refundCents > 0 { parts.append("退款收入 \(LedgerFormat.money(refundCents))") }
        return parts.joined(separator: " · ")
    }

    private func metric(_ title: String, _ cents: Int64, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            AssistantMoneyText(text: LedgerFormat.money(cents), font: .subheadline.weight(.semibold), color: tint)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: String, total: Int64?) -> some View {
        HStack {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            if let total { Text("共 \(total) 项").font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func moreText(_ value: String) -> some View {
        Text(value).font(.caption2).foregroundStyle(.secondary)
    }

    private func accountDetail(_ item: JSONValue) -> String {
        var parts: [String] = []
        if let expense = item["expenseCents"].intValue, expense != 0 { parts.append("支出 \(LedgerFormat.money(expense))") }
        if let income = item["incomeCents"].intValue, income != 0 { parts.append("收入 \(LedgerFormat.money(income))") }
        if let salary = item["salaryCents"].intValue, salary != 0 { parts.append("含工资 \(LedgerFormat.money(salary))") }
        return parts.isEmpty ? "当日没有金额变动" : parts.joined(separator: " · ")
    }

    @ViewBuilder private var issueSection: some View {
        if issueTotal == 0 {
            Label("没有发现同金额同账户的待核对线索", systemImage: "checkmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Label("\(issueTotal) 组同金额同账户线索，供核对", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(palette.warningTint)
            ForEach(Array(issueItems.prefix(3).enumerated()), id: \.offset) { _, item in
                let accountID = item["accountId"].stringValue ?? ""
                let account = metadata?.accountName(accountID) ?? "账户"
                let type = item["type"].intValue == 1 ? "收入" : "支出"
                Text("\(LedgerFormat.money(item["amountCents"].intValue ?? 0)) · \(type) · \(account) · \(item["count"].intValue ?? 0) 笔")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if issueTotal > 3 { moreText("其余 \(issueTotal - 3) 组请按原日期和账户查询明细核对") }
        }
    }
}
