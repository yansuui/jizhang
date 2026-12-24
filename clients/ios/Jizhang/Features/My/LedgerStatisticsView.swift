import SwiftUI
import Charts
import Combine

private struct LedgerStatisticsData {
    let window: LedgerStatsWindow
    let share: LedgerCategoryShare
}

@MainActor struct LedgerStatisticsView: View {
    let api: APIClient
    @State private var kind = "month"
    @State private var selectedMonth: String?
    @StateObject private var category = LedgerResource<LedgerStatisticsData>()
    @StateObject private var trend = LedgerResource<LedgerTrend>()

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 44, subtitle: "查看分类结构与月度收支趋势。")

                VStack(alignment: .leading, spacing: 16) {
                    SlidingFilterBar(
                        options: [
                            SlidingFilterOption(value: "month", title: "本月"),
                            SlidingFilterOption(value: "last30", title: "近 30 天")
                        ],
                        selection: $kind,
                        style: .blackPill,
                        scrollable: false
                    )
                    .padding(6)
                    .background(palette.cardSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.cardBorder, lineWidth: 0.75))

                    if let value = category.value {
                        summaryAndStructureCard(value, palette: palette)
                            .staggeredAppear(index: 0)
                        categoriesCard(value, palette: palette)
                            .staggeredAppear(index: 1)
                    } else if category.loading {
                        LedgerCard { LedgerLoadingView(title: "正在读取分类统计…") }
                    }
                    if let error = category.error {
                        LedgerErrorView(message: error, showingPrevious: category.value != nil) { Task { await loadCategories() } }
                    }

                    if let value = trend.value {
                        trendCard(value, palette: palette)
                            .staggeredAppear(index: 2)
                    } else if trend.loading {
                        LedgerCard { LedgerLoadingView(title: "正在读取收支趋势…") }
                    }
                    if let error = trend.error {
                        LedgerErrorView(message: error, showingPrevious: trend.value != nil) { Task { await loadTrend() } }
                    }

                    Text("收入包含工资与退款；普通支出按原始金额统计，退款单独记为收入。转账不计入收支。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 18)
                .padding(.top, -10)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("收支统计")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: kind) {
            category.clear()
            await loadCategories()
        }
        .task { await loadTrend() }
        .refreshable { await loadCategories(); await loadTrend() }
        .onReceive(api.$ledgerRevision.dropFirst()) { _ in
            Task { await loadCategories(); await loadTrend() }
        }
    }

    private func summaryAndStructureCard(_ value: LedgerStatisticsData, palette: AppThemePalette) -> some View {
        HeroOverviewCard {
            HStack {
                LedgerSectionHeading(title: value.window.label, subtitle: "按账本服务的统计区间展示")
                StatusBadgePill(title: "\(value.share.expenseCount) 笔支出", color: palette.accent)
            }

            HStack(spacing: 18) {
                LedgerMetric(title: "原始支出", value: LedgerFormat.money(value.share.expenseCents), tint: palette.expenseTint)
                LedgerMetric(title: "退款收入", value: LedgerFormat.money(value.share.refundIncomeCents), tint: palette.incomeTint)
            }

            if !value.share.items.isEmpty {
                Divider().opacity(0.6)
                SegmentedRatioBar(
                    segments: structureSegments(value.share.items, palette: palette),
                    barHeight: 12,
                    showLegend: true
                )
            }
        }
    }

    private func structureSegments(_ items: [LedgerCategoryShare.Item], palette: AppThemePalette) -> [RatioSegment] {
        let top = Array(items.prefix(4))
        var segments = top.enumerated().map { index, item in
            RatioSegment(
                id: item.id,
                label: item.categoryName,
                value: Double(max(0, item.amountCents)),
                detail: LedgerFormat.money(item.amountCents),
                color: palette.chartColor(at: index)
            )
        }
        if items.count > 4 {
            let restCents = items.dropFirst(4).reduce(Int64(0)) { $0 + max(0, $1.amountCents) }
            if restCents > 0 {
                segments.append(
                    RatioSegment(
                        id: "other-categories",
                        label: "其余 \(items.count - 4) 类",
                        value: Double(restCents),
                        detail: LedgerFormat.money(restCents),
                        color: palette.chartColor(at: 4)
                    )
                )
            }
        }
        return segments
    }

    private func categoriesCard(_ value: LedgerStatisticsData, palette: AppThemePalette) -> some View {
        LedgerCard {
            LedgerSectionHeading(title: "支出分类排行", subtitle: "占比按原始支出统计")
            if value.share.items.isEmpty {
                LedgerEmptyView(title: "这段时间还没有支出", message: "新增的支出会按分类展示在这里。", symbol: "chart.pie")
            } else {
                VStack(spacing: 12) {
                    ForEach(Array(value.share.items.enumerated()), id: \.element.id) { index, item in
                        let color = palette.chartColor(at: index)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Circle()
                                    .fill(color)
                                    .frame(width: 8, height: 8)
                                Text(item.categoryName)
                                    .font(.subheadline.weight(.semibold))
                                Spacer(minLength: 8)
                                Text(LedgerFormat.money(item.amountCents))
                                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                                    .monospacedDigit()
                                Text(item.ratio.formatted(.percent.precision(.fractionLength(1))))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            CursorProgressBar(progress: item.ratio, tint: color, height: 6, showCursor: false)
                                .accessibilityLabel(item.categoryName + "占比")
                        }
                        .padding(12)
                        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
            }
        }
    }

    private func trendCard(_ value: LedgerTrend, palette: AppThemePalette) -> some View {
        let highlighted = value.items.first(where: { $0.month == selectedMonth }) ?? value.items.last
        return LedgerCard {
            LedgerSectionHeading(title: "近六个月收支", subtitle: value.range?.label)
            if value.items.isEmpty {
                LedgerEmptyView(title: "暂无趋势数据", symbol: "chart.bar")
            } else {
                if let point = highlighted {
                    HStack(spacing: 12) {
                        StatusBadgePill(title: LedgerFormat.monthDisplay(point.month), color: palette.accent)
                        Text("收 " + LedgerFormat.money(point.incomeCents))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.incomeTint)
                            .monospacedDigit()
                        Text("支 " + LedgerFormat.money(point.netExpenseCents))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.expenseTint)
                            .monospacedDigit()
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Chart(value.items) { point in
                    BarMark(x: .value("月份", point.month), y: .value("金额", Double(point.incomeCents) / 100))
                        .foregroundStyle(by: .value("类型", "收入"))
                        .position(by: .value("类型", "收入"))
                        .cornerRadius(6)
                    BarMark(x: .value("月份", point.month), y: .value("金额", Double(point.netExpenseCents) / 100))
                        .foregroundStyle(by: .value("类型", "支出"))
                        .position(by: .value("类型", "支出"))
                        .cornerRadius(6)
                }
                .chartForegroundStyleScale(["收入": palette.incomeTint, "支出": palette.expenseTint])
                .chartYAxisLabel("元")
                .frame(height: 220)
                .accessibilityLabel("近六个月收支柱状图，准确金额列在下方")

                VStack(spacing: 8) {
                    ForEach(value.items.reversed()) { point in
                        let isSelected = highlighted?.month == point.month
                        Button {
                            withAnimation(AppMotion.snappy) { selectedMonth = point.month }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(LedgerFormat.monthDisplay(point.month)).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                                    Spacer()
                                    if let salary = point.salaryIncomeCents, let refund = point.refundIncomeCents {
                                        Text("工资 " + LedgerFormat.money(salary) + " · 退款 " + LedgerFormat.money(refund))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                HStack(spacing: 16) {
                                    LedgerMetric(title: "收入", value: LedgerFormat.money(point.incomeCents), tint: palette.incomeTint)
                                    LedgerMetric(title: "支出", value: LedgerFormat.money(point.netExpenseCents), tint: palette.expenseTint)
                                }
                            }
                            .padding(12)
                            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(isSelected ? palette.accent.opacity(0.45) : Color.clear, lineWidth: 1)
                            )
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.985))
                    }
                }
            }
        }
    }

    private func loadCategories() async {
        let requestedKind = kind
        await category.load {
            let window: LedgerStatsWindow = try await api.request(LedgerURL.path("/stats/window", [("kind", requestedKind)]))
            guard window.kind == requestedKind, window.to > window.from, TimeZone(identifier: window.timeZone) != nil else {
                throw LedgerDataError.invalidResponse
            }
            let share: LedgerCategoryShare = try await api.request(LedgerURL.path("/stats/category-share", [("from", String(window.from)), ("to", String(window.to))]))
            guard share.from == window.from, share.to == window.to,
                  share.items.allSatisfy({ $0.ratio.isFinite && $0.ratio >= 0 && $0.ratio <= 1 && $0.amountCents >= 0 }) else {
                throw LedgerDataError.invalidResponse
            }
            return LedgerStatisticsData(window: window, share: share)
        }
    }
    private func loadTrend() async { await trend.load { try await api.request("/stats/monthly-trend?months=6") } }
}
