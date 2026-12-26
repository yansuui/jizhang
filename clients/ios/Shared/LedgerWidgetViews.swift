import SwiftUI
import WidgetKit

/// The system widget families this project supports. It is declared here instead of using
/// WidgetKit's `WidgetFamily` so the app's simulator preview tests can render the very same views
/// without linking the widget extension.
enum LedgerWidgetSize: Equatable {
    case small, medium, large
}

/// Brand background shared by both widgets. The widget target hands it to
/// `.containerBackground(for: .widget)`; preview tests wrap the views with it directly.
struct LedgerWidgetBackground: View {
    var preset: AppThemePreset = AppTheme.sharedWidgetPreset()
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let colors = LedgerWidgetPalette.backgroundColors(for: renderingMode, preset: preset)
        if colors.isEmpty {
            Color.clear
        } else {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

enum LedgerWidgetPalette {
    static func backgroundColors(for mode: WidgetRenderingMode, preset: AppThemePreset) -> [Color] {
        mode == .fullColor ? preset.palette(for: .dark).widgetGradient : []
    }

    static func foreground(for mode: WidgetRenderingMode, secondary: Bool = false) -> Color {
        mode == .fullColor ? Color.white.opacity(secondary ? 0.82 : 1) : Color.primary
    }

    static func color(_ purpose: LedgerPurpose, preset: AppThemePreset = AppTheme.sharedWidgetPreset()) -> Color {
        let palette = preset.palette(for: .dark)
        return palette.widgetGradient.reduce(palette.purposeColor(purpose)) { color, stop in
            palette.readableTint(color, on: stop, minimumContrast: 3.2)
        }
    }

    static var warning: Color {
        let palette = AppTheme.sharedWidgetPreset().palette(for: .dark)
        return palette.widgetGradient.reduce(palette.warningTint) { color, stop in
            palette.readableTint(color, on: stop, minimumContrast: 4.5)
        }
    }
}

/// 记账概览: the account balance and this month's server totals.
struct LedgerBalanceWidgetView: View {
    let snapshot: LedgerWidgetSnapshot?
    let size: LedgerWidgetSize
    var sharedContainerAvailable = true

    var body: some View {
        Group {
            if let snapshot, snapshot.hasBalance {
                content(snapshot)
            } else {
                LedgerWidgetEmptyView(size: size, symbol: "banknote",
                                      sharedContainerAvailable: sharedContainerAvailable)
            }
        }
        .ledgerWidgetInk()
        .ledgerWidgetDisplayEnvironment()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func content(_ snapshot: LedgerWidgetSnapshot) -> some View {
        if size == .small {
            VStack(alignment: .leading, spacing: 3) {
                LedgerWidgetHeader(title: "记账", symbol: "chart.pie.fill")
                Spacer(minLength: 2)
                balanceAmount(snapshot, fontSize: 23)
                Spacer(minLength: 2)
                if let expense = snapshot.monthExpenseCents {
                    LedgerWidgetInlineMetric(title: "本月支出", cents: expense, compact: true)
                }
                if let income = snapshot.monthIncomeCents {
                    LedgerWidgetInlineMetric(title: "本月收入", cents: income, compact: true)
                }
                LedgerWidgetUpdatedText(updatedAt: snapshot.updatedAt, compact: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                LedgerWidgetHeader(title: "记账", symbol: "chart.pie.fill", trailing: snapshot.month)
                balanceAmount(snapshot, fontSize: 28)
                Spacer(minLength: 2)
                HStack(alignment: .bottom, spacing: 16) {
                    if let income = snapshot.monthIncomeCents {
                        LedgerWidgetMetric(title: "本月收入", cents: income)
                    }
                    if let expense = snapshot.monthExpenseCents {
                        LedgerWidgetMetric(title: "本月支出", cents: expense)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        if let assets = snapshot.totalAssetsCents {
                            LedgerWidgetTinyMetric(title: "总资产", cents: assets)
                        }
                        if let liabilities = snapshot.totalLiabilitiesCents {
                            LedgerWidgetTinyMetric(title: "总负债", cents: liabilities)
                        }
                        LedgerWidgetUpdatedText(updatedAt: snapshot.updatedAt, compact: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func balanceAmount(_ snapshot: LedgerWidgetSnapshot, fontSize: CGFloat) -> some View {
        if let total = snapshot.totalBalanceCents {
            VStack(alignment: .leading, spacing: 2) {
                Text("账户总余额").font(.caption2).ledgerWidgetInk(secondary: true)
                Text(LedgerFormat.money(total))
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("账户总余额 " + LedgerFormat.money(total))
        }
    }
}

/// 四用途: the four continuous purpose balances, with the fund evidence on the large family.
struct LedgerPurposeWidgetView: View {
    let snapshot: LedgerWidgetSnapshot?
    let size: LedgerWidgetSize
    var sharedContainerAvailable = true

    var body: some View {
        Group {
            if let snapshot, snapshot.hasPurposes {
                content(snapshot)
            } else {
                LedgerWidgetEmptyView(size: size, symbol: "square.grid.2x2.fill",
                                      sharedContainerAvailable: sharedContainerAvailable, content: .purposes)
            }
        }
        .ledgerWidgetInk()
        .ledgerWidgetDisplayEnvironment()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func content(_ snapshot: LedgerWidgetSnapshot) -> some View {
        switch size {
        case .small:
            VStack(alignment: .leading, spacing: 3) {
                LedgerWidgetHeader(title: "四用途", symbol: "square.grid.2x2.fill")
                ForEach(LedgerPurpose.allCases) { purpose in
                    LedgerWidgetPurposeRow(purpose: purpose, value: snapshot.purpose(purpose))
                }
                Spacer(minLength: 2)
                LedgerWidgetUpdatedText(updatedAt: snapshot.updatedAt, compact: true)
            }
        case .medium:
            VStack(alignment: .leading, spacing: 8) {
                LedgerWidgetHeader(title: "四用途", symbol: "square.grid.2x2.fill", trailing: snapshot.month)
                LedgerWidgetPurposeGrid(snapshot: snapshot, compact: true)
                Spacer(minLength: 0)
                if let pending = snapshot.coveragePendingCount, pending > 0 {
                    LedgerWidgetCoverageNote(pending: pending)
                }
            }
        case .large:
            VStack(alignment: .leading, spacing: 10) {
                LedgerWidgetHeader(title: "四用途资金", symbol: "square.grid.2x2.fill", trailing: snapshot.month)
                LedgerWidgetPurposeGrid(snapshot: snapshot, compact: false)
                Spacer(minLength: 0)
                if let pending = snapshot.coveragePendingCount, pending > 0 {
                    LedgerWidgetCoverageNote(pending: pending)
                } else if snapshot.coverageComplete == true {
                    Label {
                        Text("四用途已核对")
                    } icon: {
                        Image(systemName: "checkmark.seal.fill").jizhangWidgetSymbolRendering()
                    }
                    .font(.caption2)
                    .ledgerWidgetInk(secondary: true)
                }
                LedgerWidgetUpdatedText(updatedAt: snapshot.updatedAt)
            }
        }
    }
}

/// The shared empty state: the same surface explains whether data merely has not synced yet or the
/// installed signature cannot share an App Group container at all.
enum LedgerWidgetContent: Equatable { case balance, purposes }

struct LedgerWidgetEmptyView: View {
    let size: LedgerWidgetSize
    let symbol: String
    var sharedContainerAvailable = true
    var content: LedgerWidgetContent = .balance

    var heading: String { content == .purposes ? "四用途" : "记账" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LedgerWidgetHeader(title: heading, symbol: symbol)
            Spacer(minLength: 2)
            if size == .large {
                Image(systemName: symbol)
                    .jizhangWidgetSymbolRendering()
                    .font(.title3)
                    .ledgerWidgetInk(secondary: true)
                    .accessibilityHidden(true)
            }
            Text(sharedContainerAvailable ? "尚未同步" : "无法共享数据").font(.subheadline.weight(.semibold))
            Text(message).font(.caption2).ledgerWidgetInk(secondary: true)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
        }
        .ledgerWidgetInk()
        .ledgerWidgetDisplayEnvironment()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    var message: String {
        guard sharedContainerAvailable else {
            return size == .small
                ? "共享权限异常，查看 App 首页头像 → 设置。"
                : "小组件没有对应的共享权限。请在 App「首页头像 → 设置 → 桌面小组件」查看签名要求。"
        }
        if content == .purposes {
            return size == .small
                ? "打开 App 刷新四用途余额。"
                : "打开记账 App 刷新一次，即可查看四用途余额与资金核对状态。"
        }
        return size == .small
            ? "打开 App 刷新一次即可显示金额。"
            : "打开记账 App 刷新一次，即可查看账户余额与本月收支。"
    }
}

private struct LedgerWidgetHeader: View {
    let title: String
    let symbol: String
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .jizhangWidgetSymbolRendering()
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(title).font(.caption.weight(.semibold))
            Spacer(minLength: 4)
            if let trailing {
                Text(LedgerFormat.monthDisplay(trailing))
                    .font(.caption2)
                    .ledgerWidgetInk(secondary: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .ledgerWidgetInk(secondary: true)
    }
}

private struct LedgerWidgetUpdatedText: View {
    let updatedAt: Int64
    var compact = false

    var body: some View {
        (Text("更新于 ") + Text(date, style: .relative))
            .font(compact ? .caption2 : .caption)
            .ledgerWidgetInk(secondary: true)
            .lineLimit(1)
    }

    private var date: Date {
        Date(timeIntervalSince1970: Double(updatedAt) / 1_000)
    }
}

private struct LedgerWidgetMetric: View {
    let title: String
    let cents: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).ledgerWidgetInk(secondary: true)
            Text(LedgerFormat.money(cents))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title + " " + LedgerFormat.money(cents))
    }
}

private struct LedgerWidgetInlineMetric: View {
    let title: String
    let cents: Int64
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.caption2).ledgerWidgetInk(secondary: true)
            Spacer(minLength: 4)
            Text(LedgerFormat.money(cents))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title + " " + LedgerFormat.money(cents))
    }
}

private struct LedgerWidgetTinyMetric: View {
    let title: String
    let cents: Int64

    var body: some View {
        Text(title + " " + LedgerFormat.money(cents))
            .font(.caption2).monospacedDigit()
            .ledgerWidgetInk(secondary: true)
            .lineLimit(1).minimumScaleFactor(0.85)
    }
}

private struct LedgerWidgetPurposeRow: View {
    let purpose: LedgerPurpose
    let value: LedgerWidgetSnapshot.Purpose?

    var body: some View {
        HStack(spacing: 5) {
            LedgerWidgetPurposeDot(purpose: purpose)
            Text(purpose.title).font(.caption2).ledgerWidgetInk(secondary: true).lineLimit(1)
            Spacer(minLength: 4)
            Text(value.map { LedgerFormat.money($0.balanceCents) } ?? "—")
                .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(purpose.title + " " + (value.map { LedgerFormat.money($0.balanceCents) } ?? "暂无"))
    }
}

private struct LedgerWidgetPurposeGrid: View {
    let snapshot: LedgerWidgetSnapshot
    let compact: Bool

    private let columns = [GridItem(.flexible(), spacing: 8, alignment: .leading),
                           GridItem(.flexible(), spacing: 8, alignment: .leading)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: compact ? 8 : 10) {
            ForEach(LedgerPurpose.allCases) { purpose in
                LedgerWidgetPurposeCell(purpose: purpose, value: snapshot.purpose(purpose), compact: compact)
            }
        }
    }
}

private struct LedgerWidgetPurposeCell: View {
    let purpose: LedgerPurpose
    let value: LedgerWidgetSnapshot.Purpose?
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            HStack(spacing: 5) {
                LedgerWidgetPurposeDot(purpose: purpose)
                Text(purpose.title).font(.caption2).ledgerWidgetInk(secondary: true).lineLimit(1)
            }
            Text(value.map { LedgerFormat.money($0.balanceCents) } ?? "—")
                .font(.system(size: compact ? 16 : 20, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if !compact, let value {
                Text("已分配 " + LedgerFormat.money(value.fundedCents))
                    .font(.caption2).ledgerWidgetInk(secondary: true)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text("支出 " + LedgerFormat.money(value.spentCents))
                    .font(.caption2).ledgerWidgetInk(secondary: true)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        guard let value else { return purpose.title + "，暂无金额" }
        return purpose.title + "，余额 " + LedgerFormat.money(value.balanceCents)
    }
}

private struct LedgerWidgetPurposeDot: View {
    let purpose: LedgerPurpose

    var body: some View {
        Circle().fill(LedgerWidgetPalette.color(purpose))
            .frame(width: 8, height: 8)
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

private struct LedgerWidgetCoverageNote: View {
    let pending: Int

    var body: some View {
        Label {
            Text("部分资金待核对 · \(pending) 项")
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").jizhangWidgetSymbolRendering()
        }
        .font(.caption2)
        .foregroundStyle(LedgerWidgetPalette.warning)
        .widgetAccentable()
        .lineLimit(1).minimumScaleFactor(0.85)
    }
}

private struct LedgerWidgetInkModifier: ViewModifier {
    var secondary: Bool
    @Environment(\.widgetRenderingMode) private var renderingMode

    func body(content: Content) -> some View {
        content.foregroundStyle(LedgerWidgetPalette.foreground(for: renderingMode, secondary: secondary))
    }
}

private extension View {
    func ledgerWidgetInk(secondary: Bool = false) -> some View {
        modifier(LedgerWidgetInkModifier(secondary: secondary))
    }

    func ledgerWidgetDisplayEnvironment() -> some View {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
    }
}

private extension Image {
    @ViewBuilder
    func jizhangWidgetSymbolRendering() -> some View {
        if #available(iOS 18.0, *) {
            widgetAccentedRenderingMode(.accented).widgetAccentable()
        } else {
            widgetAccentable()
        }
    }
}

/// Shared with the Live Activity so the compact right side never disappears outside uploading.
enum AssistantImageActivityPresentation {
    static func compactText(for state: AssistantImageActivityAttributes.ContentState) -> String {
        if let percent = state.percent { return "\(percent)%" }
        switch state.phase {
        case .preparing: return "准备"
        case .uploading: return "上传"
        case .recognizing: return "识别"
        case .readyForReview: return "核对"
        case .failed: return "失败"
        case .cancelled: return "取消"
        }
    }

    static func accessibilityLabel(for state: AssistantImageActivityAttributes.ContentState) -> String {
        guard let percent = state.percent else { return state.phase.title }
        return state.phase.title + "，进度 \(percent)%"
    }

    static func phaseTint(_ phase: AssistantImagePhase, palette: AppThemePalette, on backgrounds: [Color]) -> Color {
        let tint: Color
        switch phase {
        case .failed: tint = palette.destructiveText
        case .readyForReview: tint = palette.incomeTint
        case .cancelled: tint = palette.headerInk
        case .preparing, .uploading, .recognizing: tint = palette.accent
        }
        return backgrounds.reduce(tint) { color, background in
            palette.readableTint(color, on: background, minimumContrast: 4.5)
        }
    }
}
