import SwiftUI
import Charts

@MainActor struct LedgerStatisticsView: View {
    let api: APIClient
    var initialMode: LedgerStatisticsMode = .categories
    var initialFilter = LedgerStatisticsFilter()

    var body: some View {
        StatisticsContent(api: api, initialMode: initialMode, initialFilter: initialFilter).id(api.identity)
    }
}

private struct StatisticsSnapshot {
    let id = UUID()
    let filter: LedgerStatisticsFilter
    let report: LedgerStatisticsReport
}

private struct StatisticsReadKey: Equatable {
    let filter: LedgerStatisticsFilter
    let revision: Int
}

@MainActor private struct StatisticsContent: View {
    @ObservedObject var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @State private var filter: LedgerStatisticsFilter
    @State private var previewMonth: String?
    @State private var direction = LedgerBillKind.expense
    @State private var mode: LedgerStatisticsMode
    @State private var allCategories = false
    @State private var flowCategories = false
    @State private var calendarCursor: Int64?
    @State private var selectedDay: String?
    @StateObject private var reports = LedgerResource<StatisticsSnapshot>()
    @StateObject private var accounts = LedgerResource<[LedgerAccount]>()
    @StateObject private var icons = LedgerResource<[String: String]>()
    @Environment(\.jizhangAccountScope) private var scope
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(api: APIClient, initialMode: LedgerStatisticsMode, initialFilter: LedgerStatisticsFilter) {
        self.api = api
        _mode = State(initialValue: initialMode)
        _filter = State(initialValue: initialFilter)
    }

    private var displayed: LedgerStatisticsReport? {
        guard let snapshot = reports.value, snapshot.filter == filter else { return nil }
        return snapshot.report
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let clock = reports.value?.report.window.calculatedAt.map {
            Date(timeIntervalSince1970: Double($0) / 1_000)
        } ?? Date()
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    AtmosphericHeaderBackdrop(height: 4)
                        .id("statistics-top")
                    VStack(alignment: .leading, spacing: 12) {
                        LedgerStatisticsFilters(filter: $filter, accounts: accounts.value ?? [], clock: clock)
                        reportLinks
                        if let error = accounts.error {
                            LedgerErrorView(message: "账户列表读取失败。" + error, showingPrevious: accounts.value != nil) {
                                Task { await loadAccounts() }
                            }
                        }
                        if let error = reports.error {
                            LedgerErrorView(message: error, showingPrevious: displayed != nil) { Task { await loadReport() } }
                        }
                        if filter.period.kind == "year" && privacy.isBalanceHidden {
                            LedgerCard {
                                Label("年度金额、占比和图表已隐藏", systemImage: "eye.slash")
                                Text("点右上角的眼睛可恢复显示。此设置与首页同步。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        } else if let report = displayed {
                            if reports.loading { ProgressView("正在刷新…").font(.caption) }
                            if report.window.kind == "year" {
                                AnnualReportOverview(api: api, report: report)
                                if report.annual?.comparable == true { comparisonCard(report) }
                            }
                            visualization(report, palette: palette)
                            if report.window.kind != "year" {
                                summaryCard(report, palette: palette)
                                comparisonCard(report)
                            }
                            trendCard(report.trend, palette: palette) { month in
                                guard let month, report.trend.items.contains(where: { $0.month == month }) else { return }
                                filter.selectMonth(month, in: report.trend.items)
                                withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) {
                                    proxy.scrollTo("statistics-top", anchor: .top)
                                }
                            }
                            Text("收入含工资和退款，退款不抵扣原始支出。结余为收入减支出，账户间转账不计入收支。")
                                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                        } else if reports.error == nil {
                            LedgerLoadingView(title: "正在读取收支统计…")
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 28)
                }
            }
            .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
            .background(palette.canvas)
            .jizhangSoftScrollEdge()
            .safeAreaInset(edge: .top, spacing: 0) {
                StatisticsModeBar(mode: $mode, palette: palette)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
            }
            .onChange(of: mode) { _, _ in proxy.scrollTo("statistics-top", anchor: .top) }
            .navigationTitle(filter.period.kind == "year" ? "年度收支报告" : "收支统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if filter.period.kind == "year" {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { privacy.toggleBalanceHidden() } label: {
                            Image(systemName: privacy.isBalanceHidden ? "eye.slash" : "eye")
                        }
                        .accessibilityLabel(privacy.isBalanceHidden ? "显示金额" : "隐藏金额")
                    }
                }
            }
        }
        .task(id: StatisticsReadKey(filter: filter, revision: api.ledgerRevision)) { await loadReport() }
        .task(id: api.ledgerRevision) { await loadAccounts() }
        .task(id: api.ledgerRevision) { await loadIcons() }
        .refreshable { await loadReport(); await loadAccounts(); await loadIcons() }
        .onChange(of: direction) { _, _ in allCategories = false }
        .onChange(of: filter) { _, _ in
            previewMonth = nil
            allCategories = false
            flowCategories = false
            calendarCursor = nil
            selectedDay = nil
        }
    }

    @ViewBuilder private var reportLinks: some View {
        if case .month(let selected) = filter.period {
            let month = selected ?? displayed.map { String(LedgerFormat.dayKey($0.window.from).prefix(7)) } ?? MonthlyBudgetSnapshot.month()
            NavigationLink {
                LedgerMonthlyReportView(api: api, month: month,
                                        account: filter.accountID, accountName: accounts.value?.first(where: { $0.id == filter.accountID })?.name)
                    .id(api.identity)
            } label: {
                HStack {
                    Label("月度收支报告", systemImage: "calendar.badge.checkmark")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                }.font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("statistics.monthlyReport")
            NavigationLink {
                LedgerSpendingHealthView(api: api, month: month, scope: scope).id(scope)
            } label: {
                HStack {
                    Label("消费健康度 · 全部账户", systemImage: "chart.bar.xaxis")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                }.font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("statistics.spendingHealth")
        }
        NavigationLink {
            LedgerSpendingHabitsView(api: api, filter: filter, source: displayed,
                                     accountName: accounts.value?.first(where: { $0.id == filter.accountID })?.name)
                .id(api.identity)
        } label: {
            HStack {
                Label("消费习惯分析", systemImage: "clock.arrow.2.circlepath")
                Spacer()
                Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
            }.font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("statistics.spendingHabits")
        if filter.period.kind != "year" {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button {
                    if case .month(let key?) = filter.period { filter.period = .year(Int(key.prefix(4))) }
                    else { filter.period = .year(nil) }
                } label: {
                    Label("年度收支报告", systemImage: "calendar.badge.clock").frame(minHeight: 44)
                }
                NavigationLink { LedgerNetAssetHistoryView(api: api, initialAccountID: filter.accountID) } label: {
                    Label("净资产历史趋势", systemImage: "chart.xyaxis.line").frame(minHeight: 44)
                }
            }
            .font(.subheadline.weight(.semibold))
        }
    }

    @ViewBuilder private func visualization(_ report: LedgerStatisticsReport, palette: AppThemePalette) -> some View {
        switch mode {
        case .categories:
            categoriesCard(report, palette: palette)
        case .flow:
            if !flowCategories {
                StatisticsFlowChart(api: api, report: report, palette: palette, icons: icons.value ?? [:], expanded: $flowCategories)
            }
            if flowCategories {
                LedgerCard {
                    LedgerSectionHeading(title: "全部支出分类", subtitle: "点击分类查看账单明细")
                    ranking(report.expenseCategories, report: report, kind: .expense, palette: palette)
                    Button("返回流向图") { flowCategories = false }.buttonStyle(.jizhangSecondary)
                }
            }
        case .calendar:
            StatisticsCalendar(api: api, report: report, palette: palette,
                               cursor: $calendarCursor, selection: $selectedDay)
                .id(reports.value?.id)
        }
    }

    // The report carries category IDs and amounts. Missing icons must never block the report.
    private func loadIcons() async {
        await icons.load {
            let page: LedgerPage<LedgerCategory> = try await api.request("/categories?includeDeleted=true")
            return Dictionary(page.items.map { ($0.id, $0.icon) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func loadAccounts() async {
        await accounts.load {
            let page: LedgerPage<LedgerAccount> = try await api.request("/accounts?includeDeleted=true")
            return page.items
        }
    }

    private func loadReport() async {
        let requested = filter
        await reports.load {
            do {
                let value: LedgerStatisticsReport = try await api.request(requested.path)
                return StatisticsSnapshot(filter: requested, report: try value.validated(for: requested))
            } catch let error as APIError where error.status == 404 {
                throw APIError(status: 404, code: "STATS_UNAVAILABLE", message: "当前服务器尚未提供收支报表，请升级服务端后重试。")
            }
        }
    }

    private func summaryCard(_ report: LedgerStatisticsReport, palette: AppThemePalette) -> some View {
        let totals = report.summary
        return HeroOverviewCard {
            HStack {
                LedgerSectionHeading(title: report.window.label, subtitle: "收支结余")
                NavigationLink {
                    let query = LedgerEntriesQuery(window: report.window, account: report.accountId, filter: .cashflow)
                    LedgerEntriesView(api: api, query: query, expectedCents: totals.surplusCents).id(api.identity)
                } label: {
                    Label("查明细", systemImage: "list.bullet.rectangle").frame(minHeight: 44)
                }
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
            }
            moneyText(totals.surplusCents, font: .system(.largeTitle, design: .rounded).weight(.bold),
                      color: totals.surplusCents < 0 ? palette.readableTint(palette.expenseTint, minimumContrast: 4.5) : .primary)
            amountPair(firstTitle: "收入", firstCents: totals.incomeCents, firstTint: palette.incomeTint,
                       secondTitle: "原始支出", secondCents: totals.expenseCents, secondTint: palette.expenseTint,
                       palette: palette, background: palette.cardSurface)
            Divider().overlay(palette.cardBorder)
            if let breakdown = totals.breakdown {
                LedgerIncomeBreakdownView(amounts: breakdown, hidden: false, collapsible: false)
            } else {
                Text("收入中含工资 " + LedgerFormat.wrappingMoney(totals.salaryIncomeCents)
                     + "、退款 " + LedgerFormat.wrappingMoney(totals.refundIncomeCents))
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func comparisonCard(_ report: LedgerStatisticsReport) -> some View {
        LedgerCard {
            LedgerSectionHeading(title: filter.period.comparisonTitle, subtitle: "对比 " + report.previousWindow.label)
            comparisonRow("收入", previous: report.previous.incomeCents, change: report.changes.income)
            Divider()
            comparisonRow("支出", previous: report.previous.expenseCents, change: report.changes.expense)
            Divider()
            comparisonRow("结余", previous: report.previous.surplusCents, change: report.changes.surplus)
            if report.previous.incomeCents == 0 || report.previous.expenseCents == 0 || report.previous.surplusCents <= 0 {
                Text("上期为零或负数时只显示金额变化。").font(.caption).foregroundStyle(.secondary)
            }
            if report.annual?.comparable == true {
                NavigationLink {
                    LedgerEntriesView(api: api, query: report.annualLedgerQuery(.cashflow, previous: true)).id(api.identity)
                } label: {
                    Label("核对上年收支", systemImage: "list.bullet.rectangle").frame(minHeight: 44)
                }
            }
        }
    }

    private func comparisonRow(_ title: String, previous: Int64, change: LedgerStatisticsReport.Change) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(title).font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text(change.description).font(.subheadline.weight(.semibold))
                Text("上期 " + LedgerFormat.wrappingMoney(previous)).font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func categoryHeadline(total: Int64, count: Int, income: Bool, palette: AppThemePalette) -> some View {
        let amount = moneyText(total, font: .system(.largeTitle, design: .rounded).bold(), color: .primary)
        let countLabel = Text("\(count) 笔账单")
            .font(.caption.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(palette.pillActiveForeground)
            .background(palette.pillActiveBackground, in: Capsule())
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    amount.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    countLabel.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) { amount; countLabel }
            }
            if income {
                Text("收入分类含退款，不含独立工资。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func categoriesCard(_ report: LedgerStatisticsReport, palette: AppThemePalette) -> some View {
        let income = direction == .income
        let items = income ? report.incomeCategories : report.expenseCategories
        let count = income ? report.summary.incomeCount : report.summary.expenseCount
        let total = income ? report.summary.categorizedIncomeCents : report.summary.expenseCents
        let listOnly = dynamicTypeSize.isAccessibilitySize || total == 0
        return LedgerCard {
            SlidingFilterBar(
                options: [SlidingFilterOption(value: LedgerBillKind.expense, title: "支出分布"),
                          SlidingFilterOption(value: LedgerBillKind.income, title: "收入分布")],
                selection: $direction, style: .underline, scrollable: dynamicTypeSize.isAccessibilitySize
            )
            categoryHeadline(total: total, count: count, income: income, palette: palette)
            if items.isEmpty {
                Label(income ? "这段时间没有收入账单" : "这段时间没有支出账单", systemImage: "chart.pie")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                // The chart and the detailed list are alternate presentations of the
                // same categories. Keeping both on screen makes every category appear
                // twice after expanding the list.
                if !listOnly && !allCategories {
                    StatisticsTreemap(api: api, report: report, kind: direction, palette: palette, icons: icons.value ?? [:], expanded: $allCategories)
                }
                if allCategories || listOnly {
                    ranking(items, report: report, kind: direction, palette: palette)
                }
                if !listOnly {
                    Button(allCategories ? "返回分类图" : "查看全部 \(items.count) 个分类") { allCategories.toggle() }
                        .buttonStyle(.jizhangSecondary)
                }
            }
        }
    }

    private func ranking(_ items: [LedgerStatisticsReport.Category], report: LedgerStatisticsReport,
                         kind: LedgerBillKind, palette: AppThemePalette) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            categoryLink(item, index: index, report: report, kind: kind, palette: palette)
        }
    }

    private func categoryLink(_ item: LedgerStatisticsReport.Category, index: Int,
                              report: LedgerStatisticsReport, kind: LedgerBillKind, palette: AppThemePalette) -> some View {
        let query = report.billQuery(categoryID: item.id, kind: kind)
        let amount = LedgerFormat.money(item.amountCents)
        let percent = item.ratio.formatted(.percent.precision(.fractionLength(1)))
        let label = "\(item.categoryName)，\(amount)，\(percent)，查看\(kind.title)明细"
        return NavigationLink {
            BillsView(api: api, initialQuery: query)
        } label: {
            categoryRow(item, index: index, palette: palette)
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.985))
        .accessibilityLabel(label)
    }

    private func categoryRow(_ item: LedgerStatisticsReport.Category, index: Int, palette: AppThemePalette) -> some View {
        let color = palette.readableTint(palette.chartColor(at: index), on: palette.elevatedRow)
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text(item.categoryName).fixedSize()
                    Spacer(minLength: 4)
                    Text(LedgerFormat.money(item.amountCents)).monospacedDigit().fixedSize()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.categoryName)
                    Text(LedgerFormat.wrappingMoney(item.amountCents)).monospacedDigit()
                }
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            HStack(spacing: 10) {
                CursorProgressBar(progress: item.ratio, tint: color, height: 6, showCursor: false)
                Text(item.ratio.formatted(.percent.precision(.fractionLength(1))))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            }
        }
        .frame(minHeight: 44)
        .padding(12)
        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    private func trendCard(_ value: LedgerTrend, palette: AppThemePalette, select: @escaping (String?) -> Void) -> some View {
        let highlighted = value.preview(month: previewMonth, filter: filter)
        let title = filter.period.kind == "year" ? "全年月度收支" : "月度收支趋势"
        return LedgerCard {
            LedgerSectionHeading(title: title, subtitle: value.displayRange)
            if value.truncated == true {
                Text("图表仅列区间最后 12 个月，汇总、排行和对比涵盖完整区间。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if filter.period.kind == "custom" || filter.period.kind == "last30" {
                Text("仅统计区间内的收支。长按柱形预览，点下方月份查看整月统计。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("长按或滑动柱形预览收支，点下方月份查看整月统计。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            trendChart(value.items, highlighted: highlighted?.month, palette: palette)
            if let highlighted {
                Text(LedgerFormat.monthDisplay(highlighted.month) + " · 收入 " + LedgerFormat.wrappingMoney(highlighted.incomeCents)
                     + " · 支出 " + LedgerFormat.wrappingMoney(highlighted.netExpenseCents))
                    .font(.caption.weight(.medium)).monospacedDigit().privacySensitive()
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(value.items.reversed()) { point in
                let selected = highlighted?.month == point.month
                Button { select(point.month) } label: {
                    trendRow(point, selected: selected, palette: palette)
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.985))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint("查看该月完整收支与分类排行")
            }
        }
    }

    private func trendRow(_ point: LedgerTrendPoint, selected: Bool, palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(LedgerFormat.monthDisplay(point.month)).font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                    .foregroundStyle(palette.readableTint(palette.accent, on: palette.elevatedRow, minimumContrast: 4.5))
            }
            amountPair(firstTitle: "收入", firstCents: point.incomeCents, firstTint: palette.incomeTint,
                       secondTitle: "支出", secondCents: point.netExpenseCents, secondTint: palette.expenseTint,
                       palette: palette, background: palette.elevatedRow)
            if let surplus = point.surplusCents {
                Text("结余 " + LedgerFormat.wrappingMoney(surplus))
                    .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.primary)
            }
            if let salary = point.salaryIncomeCents, let refund = point.refundIncomeCents {
                Text("工资 " + LedgerFormat.wrappingMoney(salary) + " · 退款 " + LedgerFormat.wrappingMoney(refund))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? palette.readableTint(palette.accent) : .clear, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    private func trendChart(_ items: [LedgerTrendPoint], highlighted: String?, palette: AppThemePalette) -> some View {
        let stride = items.count > 6 ? 2 : 1
        let labels = items.enumerated().compactMap { index, point in index % stride == 0 ? point.month : nil }
        return Chart {
            ForEach(items) { point in
                let width = MarkDimension.ratio(highlighted == point.month ? 0.94 : 0.68)
                BarMark(x: .value("月份", point.month), y: .value("金额", Double(point.incomeCents) / 100), width: width)
                    .foregroundStyle(by: .value("类型", "收入"))
                    .position(by: .value("类型", "收入"))
                    .cornerRadius(4)
                    .accessibilityLabel(Text(LedgerFormat.monthDisplay(point.month) + "收入"))
                    .accessibilityValue(Text(LedgerFormat.money(point.incomeCents)))
                BarMark(x: .value("月份", point.month), y: .value("金额", Double(point.netExpenseCents) / 100), width: width)
                    .foregroundStyle(by: .value("类型", "支出"))
                    .position(by: .value("类型", "支出"))
                    .cornerRadius(4)
                    .accessibilityLabel(Text(LedgerFormat.monthDisplay(point.month) + "支出"))
                    .accessibilityValue(Text(LedgerFormat.money(point.netExpenseCents)))
            }
            if let highlighted {
                RuleMark(x: .value("所选月份", highlighted))
                    .foregroundStyle(palette.readableTint(palette.accent))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartForegroundStyleScale([
            "收入": palette.readableTint(palette.incomeTint),
            "支出": palette.readableTint(palette.expenseTint)
        ])
        .chartXSelection(value: $previewMonth)
        .chartXAxis {
            AxisMarks(values: labels) { axis in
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
        .accessibilityLabel("月度收支柱状图，可预览收支。点下方月份查看整月统计。")
    }

    private func moneyText(_ cents: Int64, font: Font, color: Color) -> some View {
        ViewThatFits(in: .horizontal) {
            RollingMoneyText(text: LedgerFormat.money(cents), font: font, color: color)
                .fixedSize(horizontal: true, vertical: false)
            Text(LedgerFormat.wrappingMoney(cents)).font(font).foregroundStyle(color)
                .monospacedDigit().fixedSize(horizontal: false, vertical: true).privacySensitive()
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
            moneyText(cents, font: .system(.headline, design: .rounded).weight(.bold),
                      color: palette.readableTint(tint, on: background, minimumContrast: 4.5))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

}

@MainActor private struct StatisticsModeBar: View {
    @Binding var mode: LedgerStatisticsMode
    let palette: AppThemePalette
    @Namespace private var slide
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 4) {
            ForEach(LedgerStatisticsMode.allCases, id: \.self) { item in
                let selected = mode == item
                Button { mode = item } label: {
                    HStack(spacing: 5) {
                        if typeSize <= .xLarge {
                            Image(systemName: item.symbol).accessibilityHidden(true)
                        }
                        Text(item.rawValue).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? palette.pillActiveForeground : palette.headerInk)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background {
                        if selected {
                            Capsule().fill(palette.pillActiveBackground)
                                .matchedGeometryEffect(id: "statistics-mode", in: slide)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(palette.cardSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.cardBorder, lineWidth: 0.75))
        .animation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion), value: mode)
        .sensoryFeedback(.selection, trigger: mode)
    }
}
