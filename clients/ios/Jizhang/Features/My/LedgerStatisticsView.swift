import SwiftUI
import Charts
import Combine

struct LedgerStatisticsData {
    let window: LedgerStatsWindow
    let share: LedgerCategoryShare

    func isCurrent(kind: String) -> Bool { window.kind == kind }

    /// Drill into the exact interval that produced the displayed server amounts, not a new local date.
    func billQuery(categoryID: String) -> LedgerBillQuery {
        LedgerBillQuery(type: 0, categoryId: categoryID, from: window.from, to: window.to)
    }
}

extension LedgerTrend {
    /// Use the returned month keys, including when the requested range crosses New Year.
    var displayRange: String? {
        guard let first = items.first?.month, let last = items.last?.month else { return nil }
        if first == last { return LedgerFormat.monthDisplay(first) }
        return LedgerFormat.monthDisplay(first) + " 至 " + LedgerFormat.monthDisplay(last)
    }
}

struct LedgerStatisticsSelection: Equatable {
    private(set) var month: String?

    mutating func select(_ proposed: String?, in points: [LedgerTrendPoint]) {
        guard let proposed, points.contains(where: { $0.month == proposed }) else { return }
        month = proposed
    }

    func highlighted(in points: [LedgerTrendPoint]) -> LedgerTrendPoint? {
        points.first(where: { $0.month == month }) ?? points.last
    }
}

@MainActor struct LedgerStatisticsView: View {
    let api: APIClient
    @State private var kind = "month"
    @State private var selection = LedgerStatisticsSelection()
    @StateObject private var category = LedgerResource<LedgerStatisticsData>()
    @StateObject private var trend = LedgerResource<LedgerTrend>()
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 44, subtitle: "查看分类结构与月度收支趋势。")
                VStack(alignment: .leading, spacing: 16) {
                    SlidingFilterBar(
                        options: [SlidingFilterOption(value: "month", title: "本月"),
                                  SlidingFilterOption(value: "last30", title: "近 30 天")],
                        selection: $kind, style: .blackPill, scrollable: false
                    )
                    .padding(6)
                    .background(palette.cardSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.cardBorder, lineWidth: 0.75))

                    if let value = category.value {
                        // Keep the last valid cards and heights while the next interval is loading.
                        if category.loading || !value.isCurrent(kind: kind) {
                            HStack(spacing: 8) {
                                if category.loading { ProgressView().controlSize(.small) }
                                Text(category.loading ? "正在更新区间，暂显示「\(value.window.label)」。" : "当前仍显示「\(value.window.label)」，请重试更新区间。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.accessibilityElement(children: .combine)
                        }
                        summaryAndStructureCard(value, palette: palette)
                        categoriesCard(value, palette: palette)
                    } else if category.loading {
                        LedgerLoadingView(title: "正在读取分类统计…")
                    }
                    if let error = category.error {
                        LedgerErrorView(message: error, showingPrevious: category.value != nil) { Task { await loadCategories() } }
                    }

                    if let value = trend.value {
                        trendCard(value, palette: palette)
                    } else if trend.loading {
                        LedgerLoadingView(title: "正在读取收支趋势…")
                    }
                    if let error = trend.error {
                        LedgerErrorView(message: error, showingPrevious: trend.value != nil) { Task { await loadTrend() } }
                    }
                    Text("收入包含工资与退款；普通支出按原始金额统计，退款单独记为收入。转账不计入收支。")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("收支统计")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: kind) { await loadCategories() }
        .task { await loadTrend() }
        .refreshable { await loadCategories(); await loadTrend() }
        .onReceive(api.$ledgerRevision.dropFirst()) { _ in Task { await loadCategories(); await loadTrend() } }
    }

    private func summaryAndStructureCard(_ value: LedgerStatisticsData, palette: AppThemePalette) -> some View {
        HeroOverviewCard {
            LedgerSectionHeading(title: value.window.label, subtitle: "按账本服务的统计区间展示")
            StatusBadgePill(title: "\(value.share.expenseCount) 笔支出", color: palette.accent)
            amountPair(firstTitle: "原始支出", firstCents: value.share.expenseCents, firstTint: palette.expenseTint,
                       secondTitle: "退款收入", secondCents: value.share.refundIncomeCents, secondTint: palette.incomeTint,
                       palette: palette, background: palette.cardSurface)
            if !value.share.items.isEmpty {
                Divider().overlay(palette.cardBorder)
                SegmentedRatioBar(
                    segments: structureSegments(value.share.items, palette: palette),
                    barHeight: 12, showLegend: value.share.items.count <= 4
                )
            }
        }
    }

    private func structureSegments(_ items: [LedgerCategoryShare.Item], palette: AppThemePalette) -> [RatioSegment] {
        // Every segment copies a server category amount. No client aggregate substitutes for a total.
        items.enumerated().map { index, item in
            RatioSegment(id: item.id, label: item.categoryName, value: Double(item.amountCents),
                         detail: LedgerFormat.money(item.amountCents), color: palette.chartColor(at: index))
        }
    }

    private func categoriesCard(_ value: LedgerStatisticsData, palette: AppThemePalette) -> some View {
        LedgerCard {
            LedgerSectionHeading(title: "支出分类排行", subtitle: "占比按原始支出统计 · 点击查看账单")
            if value.share.items.isEmpty {
                Label("这段时间还没有支出", systemImage: "chart.pie").foregroundStyle(.secondary)
                Text("新增的支出会按分类展示在这里。").font(.footnote).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 12) {
                    ForEach(Array(value.share.items.enumerated()), id: \.element.id) { index, item in
                        let color = palette.readableTint(palette.chartColor(at: index), on: palette.elevatedRow)
                        NavigationLink {
                            BillsView(api: api, initialQuery: value.billQuery(categoryID: item.categoryId))
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Circle().fill(color).frame(width: 8, height: 8)
                                    Text(item.categoryName).font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary).lineLimit(2)
                                    Spacer(minLength: 4)
                                    Text(LedgerFormat.money(item.amountCents))
                                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                                        .monospacedDigit().foregroundStyle(.primary)
                                        .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                }
                                HStack(spacing: 10) {
                                    CursorProgressBar(progress: item.ratio, tint: color, height: 6, showCursor: false)
                                    Text(item.ratio.formatted(.percent.precision(.fractionLength(1))))
                                        .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            .frame(minHeight: 44)
                            .padding(12)
                            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.985))
                        .accessibilityLabel(item.categoryName + "，" + LedgerFormat.money(item.amountCents) + "，查看该区间支出账单")
                    }
                }
            }
        }
    }

    private func trendCard(_ value: LedgerTrend, palette: AppThemePalette) -> some View {
        let highlighted = selection.highlighted(in: value.items)
        return LedgerCard {
            LedgerSectionHeading(title: "近六个月收支", subtitle: value.displayRange)
            if value.items.isEmpty {
                Label("暂无趋势数据", systemImage: "chart.bar").foregroundStyle(.secondary)
            } else {
                if let point = highlighted {
                    VStack(alignment: .leading, spacing: 10) {
                        StatusBadgePill(title: LedgerFormat.monthDisplay(point.month), color: palette.accent)
                        amountPair(firstTitle: "收入", firstCents: point.incomeCents, firstTint: palette.incomeTint,
                                   secondTitle: "支出", secondCents: point.netExpenseCents, secondTint: palette.expenseTint,
                                   palette: palette, background: palette.elevatedRow)
                    }
                    .padding(12)
                    .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                Chart {
                    ForEach(value.items) { point in
                        // Vary width rather than fading unselected amounts below the contrast floor.
                        let width = MarkDimension.ratio(highlighted?.month == point.month ? 0.94 : 0.68)
                        BarMark(x: .value("月份", point.month), y: .value("金额", Double(point.incomeCents) / 100), width: width)
                            .foregroundStyle(by: .value("类型", "收入"))
                            .position(by: .value("类型", "收入"))
                            .cornerRadius(5)
                            .accessibilityLabel(Text(LedgerFormat.monthDisplay(point.month) + "收入"))
                            .accessibilityValue(Text(LedgerFormat.money(point.incomeCents)))
                        BarMark(x: .value("月份", point.month), y: .value("金额", Double(point.netExpenseCents) / 100), width: width)
                            .foregroundStyle(by: .value("类型", "支出"))
                            .position(by: .value("类型", "支出"))
                            .cornerRadius(5)
                            .accessibilityLabel(Text(LedgerFormat.monthDisplay(point.month) + "支出"))
                            .accessibilityValue(Text(LedgerFormat.money(point.netExpenseCents)))
                    }
                    if let point = highlighted {
                        RuleMark(x: .value("所选月份", point.month))
                            .foregroundStyle(palette.readableTint(palette.accent))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartForegroundStyleScale([
                    "收入": palette.readableTint(palette.incomeTint),
                    "支出": palette.readableTint(palette.expenseTint)
                ])
                .chartXSelection(value: Binding(get: { selection.highlighted(in: value.items)?.month }, set: { selection.select($0, in: value.items) }))
                .chartXAxis {
                    AxisMarks(values: value.items.map(\.month)) { axis in
                        AxisGridLine().foregroundStyle(palette.cardBorder)
                        AxisTick()
                        AxisValueLabel {
                            if let month = axis.as(String.self) {
                                Text(LedgerFormat.shortMonthDisplay(month)).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartYAxisLabel("元")
                .frame(height: 220)
                .accessibilityLabel("近六个月收支柱状图，可选择月份；准确金额列在下方")

                VStack(spacing: 8) {
                    ForEach(value.items.reversed()) { point in
                        let isSelected = highlighted?.month == point.month
                        Button {
                            withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) {
                                selection.select(point.month, in: value.items)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(LedgerFormat.monthDisplay(point.month)).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                                    Spacer(minLength: 4)
                                    if isSelected { Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(palette.readableTint(palette.accent, on: palette.elevatedRow, minimumContrast: 4.5)) }
                                }
                                amountPair(firstTitle: "收入", firstCents: point.incomeCents, firstTint: palette.incomeTint,
                                           secondTitle: "支出", secondCents: point.netExpenseCents, secondTint: palette.expenseTint,
                                           palette: palette, background: palette.elevatedRow)
                                if let salary = point.salaryIncomeCents, let refund = point.refundIncomeCents {
                                    Text("工资 " + LedgerFormat.money(salary) + " · 退款 " + LedgerFormat.money(refund))
                                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(12)
                            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isSelected ? palette.readableTint(palette.accent).opacity(0.6) : .clear, lineWidth: 1))
                            .contentShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.985))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
    }

    @ViewBuilder private func amountPair(firstTitle: String, firstCents: Int64, firstTint: Color,
                                         secondTitle: String, secondCents: Int64, secondTint: Color,
                                         palette: AppThemePalette, background: Color) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                amountMetric(firstTitle, cents: firstCents, tint: firstTint, palette: palette, background: background)
                amountMetric(secondTitle, cents: secondCents, tint: secondTint, palette: palette, background: background)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    amountMetric(firstTitle, cents: firstCents, tint: firstTint, palette: palette, background: background)
                        .fixedSize(horizontal: true, vertical: false)
                    amountMetric(secondTitle, cents: secondCents, tint: secondTint, palette: palette, background: background)
                        .fixedSize(horizontal: true, vertical: false)
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    amountMetric(firstTitle, cents: firstCents, tint: firstTint, palette: palette, background: background)
                    amountMetric(secondTitle, cents: secondCents, tint: secondTint, palette: palette, background: background)
                }
            }
        }
    }

    private func amountMetric(_ title: String, cents: Int64, tint: Color,
                              palette: AppThemePalette, background: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            RollingMoneyText(text: LedgerFormat.money(cents), font: .system(.headline, design: .rounded).weight(.bold),
                             color: palette.readableTint(tint, on: background, minimumContrast: 4.5), minimumScaleFactor: 0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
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
