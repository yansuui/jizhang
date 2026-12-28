import SwiftUI

@MainActor final class LedgerResource<Value>: ObservableObject {
    @Published private(set) var value: Value?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    private var generation = 0

    func load(_ operation: @MainActor () async throws -> Value) async {
        generation += 1
        let ticket = generation
        loading = true
        error = nil
        defer { if generation == ticket { loading = false } }
        do {
            let result = try await operation()
            guard generation == ticket, !Task.isCancelled else { return }
            value = result
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func clear() {
        generation += 1
        value = nil
        error = nil
        loading = false
    }
}

struct LedgerCard<Content: View>: View {
    let content: Content
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 16) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(palette.isDark ? 0.22 : 0.045), radius: 14, y: 6)
    }
}

struct LedgerSectionHeading: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline.weight(.bold))
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LedgerLoadingView: View {
    var title = "正在读取…"
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 28)
    }
}

/// Error-card text and retry fill must be resolved together: stacking warning tints
/// twice made the retry label unreadable in light mode despite a valid base palette.
struct LedgerErrorColors {
    let ink: Color
    let cardTint: Color
    let retryFill: Color

    init(palette: AppThemePalette) {
        ink = palette.warningTint
        cardTint = ink.opacity(palette.isDark ? 0.14 : 0.09)
        retryFill = palette.cardSurface
    }
}

struct LedgerErrorView: View {
    let message: String
    var showingPrevious = false
    var retry: (() -> Void)? = nil
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let colors = LedgerErrorColors(palette: palette)
        VStack(alignment: .leading, spacing: 10) {
            Label(showingPrevious ? "刷新失败，当前为上次读取的数据" : "暂时无法读取", systemImage: "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(colors.ink)
            Text(message).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            if let retry {
                Button(action: retry) {
                    Text("重试")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(colors.ink)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(colors.retryFill, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.95))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(colors.cardTint, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

struct LedgerEmptyView: View {
    let title: String
    var message: String = "有新的记录后，会显示在这里。"
    var symbol: String = "tray"
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 56, height: 56)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 28)
    }
}

struct LedgerMetric: View {
    let title: String
    let value: String
    var tint: Color = .primary
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            RollingMoneyText(text: value, font: .system(.title3, design: .rounded).weight(.bold), color: tint, minimumScaleFactor: 0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The home card keeps the income rows folded. The scoped report shows the same rows inline.
struct LedgerIncomeBreakdownView: View {
    let amounts: LedgerIncomeBreakdown
    let hidden: Bool
    let collapsible: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if collapsible {
                DisclosureGroup {
                    details.padding(.top, 8)
                } label: {
                    netAmount.frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityHint("展开或收起本月收入构成和退款说明")
            } else {
                netAmount
                details
            }
        }
        .foregroundStyle(.primary)
    }

    private var netAmount: some View {
        row(collapsible ? "本月净消费" : "净消费", cents: amounts.netConsumptionCents)
            .font(.headline)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("净消费 = 原始支出 − 当期退款。跨月退款按到账时间计算，退款超过支出时净消费为负。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            row("普通收入", cents: amounts.ordinaryIncomeCents)
            row("工资", cents: amounts.salaryIncomeCents)
            row("当期退款", cents: amounts.refundIncomeCents)
            Divider()
            row("不含退款的收入", cents: amounts.incomeExcludingRefundsCents).fontWeight(.semibold)
            Text("总收入减去当期退款，等于普通收入与工资之和。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }

    private func row(_ title: String, cents: Int64) -> some View {
        let amount = Text(HomePrivacyPresentation.money(cents, hidden: hidden, wrapping: true))
            .monospacedDigit()
            .accessibilityLabel(hidden ? "金额已隐藏" : LedgerFormat.money(cents))
            .privacySensitive()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).fixedSize()
                Spacer(minLength: 0)
                amount.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                amount
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Resolve icon ink against the darkest shared row and then use a lighter tile tint,
/// so both the icon and its own backdrop stay visible after compositing.
struct LedgerSymbolColors {
    let ink: Color
    let fill: Color

    init(color: Color, palette: AppThemePalette) {
        ink = palette.readableTint(color, on: palette.elevatedRow, minimumContrast: 4.0)
        fill = ink.opacity(0.08)
    }
}

struct LedgerSymbol: View {
    let name: String
    var color: Color? = nil
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let colors = LedgerSymbolColors(color: color ?? palette.accent, palette: palette)
        Image(systemName: name).font(.system(size: 17, weight: .semibold))
            .foregroundStyle(colors.ink).frame(width: 42, height: 42)
            .background(colors.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Maps payment channels and accounts to intuitive brand-aligned colors (e.g., Alipay blue,
/// WeChat green, bank indigo/red, cash amber) instead of arbitrary list-index colors.
enum AccountBrandColor {
    static func color(name: String, type: Int, fallbackIndex: Int, palette: AppThemePalette) -> Color {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dark = palette.isDark
        let wechatGreen = dark ? Color(red: 0.16, green: 0.82, blue: 0.47) : Color(red: 0.02, green: 0.58, blue: 0.28)
        let alipayBlue = dark ? Color(red: 0.27, green: 0.58, blue: 1.00) : Color(red: 0.09, green: 0.47, blue: 1.00)
        let creditRed = dark ? Color(red: 0.95, green: 0.43, blue: 0.39) : Color(red: 0.82, green: 0.24, blue: 0.20)
        let bankIndigo = dark ? Color(red: 0.54, green: 0.46, blue: 0.96) : Color(red: 0.43, green: 0.35, blue: 0.82)
        let bankGreen = dark ? Color(red: 0.14, green: 0.72, blue: 0.58) : Color(red: 0.00, green: 0.56, blue: 0.42)
        let cashAmber = dark ? Color(red: 0.96, green: 0.70, blue: 0.24) : Color(red: 0.72, green: 0.45, blue: 0.02)

        if normalized.contains("微信") || normalized.contains("wechat") {
            return wechatGreen
        }
        if normalized.contains("支付宝") || normalized.contains("alipay") || normalized.contains("花呗") || normalized.contains("余额宝") {
            return alipayBlue
        }
        if normalized.contains("农行") || normalized.contains("农业银行") || normalized.contains("邮政") || normalized.contains("邮储") {
            return bankGreen
        }
        if normalized.contains("招行") || normalized.contains("招商") || normalized.contains("工行") || normalized.contains("工商")
            || normalized.contains("中行") || normalized.contains("中国银行") || normalized.contains("中信")
            || normalized.contains("广发") || normalized.contains("平安") || normalized.contains("信用卡") || normalized.contains("白条") {
            return creditRed
        }
        if normalized.contains("银行") || normalized.contains("储蓄") || normalized.contains("建行") || normalized.contains("交行")
            || normalized.contains("浦发") || normalized.contains("兴业") {
            return bankIndigo
        }
        if normalized.contains("现金") || normalized.contains("钱包") {
            return cashAmber
        }
        switch type {
        case 4: return wechatGreen
        case 3: return alipayBlue
        case 2: return creditRed
        case 1: return bankIndigo
        case 0: return cashAmber
        default: return palette.chartColor(at: fallbackIndex)
        }
    }
}

/// Pure display model for `LedgerTransactionRow` that removes duplicate title/category/refund labels.
struct LedgerTransactionRowDisplay: Equatable {
    let title: String
    let subtitleParts: [String]
    let showsRefundBadge: Bool

    static func make(transaction: LedgerTransaction, metadata: LedgerMetadata) -> Self {
        let categoryName = metadata.categoryName(transaction.categoryId)
        let accountName = metadata.accountName(transaction.accountId)
        let trimmedNote = transaction.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedNote.isEmpty ? categoryName : trimmedNote

        var parts: [String] = []
        let categoryDuplicatesTitle = categoryName == title
        let categoryDuplicatesRefund = transaction.isRefund && categoryName.contains("退款")
        if !categoryDuplicatesTitle && !categoryDuplicatesRefund {
            parts.append(categoryName)
        }
        parts.append(accountName)
        parts.append(LedgerFormat.timeOnly(transaction.date))

        let showsRefundBadge = transaction.isRefund && !title.contains("退款")
        return Self(title: title, subtitleParts: parts, showsRefundBadge: showsRefundBadge)
    }
}

struct LedgerTransactionRow: View {
    let transaction: LedgerTransaction
    let metadata: LedgerMetadata
    var hideAmount = false
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let isIncome = transaction.type == .income
        let semanticColor: Color = isIncome ? palette.incomeTint : palette.expenseTint
        let symbol = LedgerCategoryVisuals.symbol(for: transaction, metadata: metadata)
        let symbolColor = LedgerCategoryVisuals.color(for: transaction, metadata: metadata, palette: palette)
        let display = LedgerTransactionRowDisplay.make(transaction: transaction, metadata: metadata)
        let subtitleText = display.subtitleParts.joined(separator: " · ")
        let kindLabel = transaction.isRefund ? "退款" : (isIncome ? "收入" : "支出")
        let amountSummary = hideAmount ? "金额已隐藏" : (transaction.sign + LedgerFormat.money(transaction.amountCents))

        HStack(alignment: .center, spacing: 12) {
            LedgerSymbol(name: symbol, color: symbolColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(display.title)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                Text(hideAmount ? "••••" : (transaction.sign + LedgerFormat.money(transaction.amountCents)))
                    .font(.system(.subheadline, design: .rounded).weight(.bold)).monospacedDigit()
                    .foregroundStyle(hideAmount ? Color.secondary : semanticColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
                    .privacySensitive()
                if display.showsRefundBadge {
                    StatusBadgePill(title: "退款", color: palette.incomeTint)
                }
            }
        }.padding(.vertical, 6)
            // A plain-styled Button only hit-tests its drawn subviews, so the gap between the note
            // and the amount used to be inert. Fill the row's own frame with the tap target.
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(kindLabel)，\(display.title)，\(subtitleText)，\(amountSummary)")
    }
}

struct LedgerFieldRow: View {
    let title: String
    let value: String
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.font(.subheadline).padding(.vertical, 4)
    }
}
