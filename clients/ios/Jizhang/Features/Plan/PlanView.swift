import SwiftUI

/// Prefer an unshrunk single line; wrap at thousands groups instead of hiding cents or tiny type.
struct PlanMoneyText: View {
    let cents: Int64
    var font: Font = .body
    var color: Color = .primary

    var body: some View {
        ViewThatFits(in: .horizontal) {
            RollingMoneyText(text: LedgerFormat.money(cents), font: font, color: color, minimumScaleFactor: 0.75)
                .fixedSize(horizontal: true, vertical: true)
            Text(LedgerFormat.wrappingMoney(cents))
                .font(font).foregroundStyle(color).monospacedDigit()
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.money(cents))
    }
}

struct PlanFundGridMetrics {
    let width: CGFloat
    let spacing: CGFloat
    let count: Int
    let cellHeight: CGFloat
    var cellWidth: CGFloat { max(0, (width - spacing) / 2) }
    var size: CGSize {
        let rows = (count + 1) / 2
        return CGSize(width: width, height: CGFloat(rows) * cellHeight + CGFloat(max(0, rows - 1)) * spacing)
    }

    init(width: CGFloat, heights: [CGFloat], spacing: CGFloat = 12) {
        self.width = max(0, width); self.spacing = spacing; count = heights.count
        cellHeight = max(0, heights.max() ?? 0)
    }

    func frame(at index: Int) -> CGRect {
        CGRect(x: CGFloat(index % 2) * (cellWidth + spacing), y: CGFloat(index / 2) * (cellHeight + spacing),
               width: cellWidth, height: cellHeight)
    }
}

/// All four cells share the largest measured height, including wrapped money and Dynamic Type.
private struct PlanFundGridLayout: Layout {
    let spacing: CGFloat

    private func dimensions(_ proposal: ProposedViewSize, _ subviews: Subviews) -> PlanFundGridMetrics {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let width = max(0, proposal.width ?? (ideal * 2 + spacing))
        let cell = max(0, (width - spacing) / 2)
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }
        return PlanFundGridMetrics(width: width, heights: heights, spacing: spacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        dimensions(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = dimensions(ProposedViewSize(width: bounds.width, height: nil), subviews)
        for index in subviews.indices {
            let frame = sizes.frame(at: index).offsetBy(dx: bounds.minX, dy: bounds.minY)
            subviews[index].place(
                at: frame.origin, anchor: .topLeading, proposal: ProposedViewSize(frame.size)
            )
        }
    }
}

@MainActor struct PlanView: View {
    @ObservedObject var api: APIClient
    @StateObject private var summary = LedgerResource<LedgerFundSummary>()
    @StateObject private var spendingAlerts = LedgerResource<SpendingAlertsPage>()
    @StateObject private var fixedExpenses = LedgerResource<FixedExpenseBook>()
    @StateObject private var savings = LedgerResource<SavingsGoalBook>()
    @Environment(\.scenePhase) private var phase
    @Environment(\.jizhangAccountScope) private var accountScope
    @StateObject private var configuration = LedgerResource<LedgerFundConfiguration>()
    @StateObject private var salaryEditor = PlanEditorState()
    @StateObject private var ratioEditor = PlanEditorState()
    @StateObject private var history = PlanHistoryStore()
    @State private var activeSheet: EditorSheet?
    @State private var coverageExpanded = false

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum EditorSheet: String, Identifiable {
        case salary, income, ratios, history, guide
        var id: String { rawValue }
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 12)

                VStack(alignment: .leading, spacing: 16) {
                    heroSummaryCard(palette: palette)
                        .staggeredAppear(index: 0)

                    LedgerCard { MonthlyBudgetSummary(api: api) }
                    LedgerCard { SpendingAlertsSummary(api: api, resource: spendingAlerts) }
                    LedgerCard { FixedExpenseSummary(api: api, resource: fixedExpenses) }
                    LedgerCard { SavingsGoalSummary(api: api, resource: savings) }

                    if let error = summary.error {
                        LedgerErrorView(message: error, showingPrevious: summary.value != nil) { Task { await loadSummary() } }
                    }

                    if let value = summary.value {
                        if !value.coverage.complete {
                            coverageNotice(value.coverage, palette: palette)
                                .staggeredAppear(index: 1)
                        }
                        purposeSection(value, palette: palette)
                            .staggeredAppear(index: 2)
                    } else {
                        historyButton(palette: palette)
                    }

                    if let value = configuration.value {
                        ratioCard(value, palette: palette)
                            .staggeredAppear(index: 3)
                    }
                    if let error = configuration.error {
                        LedgerErrorView(message: "分配设置：" + error, showingPrevious: configuration.value != nil) { Task { await loadConfiguration() } }
                    }

                    historyReferenceCard(palette: palette)
                        .staggeredAppear(index: 4)
                    if let value = summary.value {
                        Text("更新于 " + LedgerFormat.date(value.asOf, time: true))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("四用途资金")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink { LedgerSalariesView(api: api) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "banknote")
                        Text("工资").font(.subheadline.weight(.medium))
                    }
                }
                .accessibilityLabel("工资记录")
            }
        }
        .task { await loadSummary() }
        .task { await loadConfiguration() }
        .task(id: api.ledgerRevision) { await loadSavings() }
        .task(id: api.ledgerRevision) { await loadFixedExpenses() }
        .task(id: api.ledgerRevision) { await loadSpendingAlerts() }
        .refreshable {
            async let alerts: Void = loadSpendingAlerts()
            await loadFixedExpenses(); await loadSavings(); await loadSummary(); await loadConfiguration()
            await alerts
        }
        .onChange(of: phase) { _, value in
            if value == .active {
                Task { await loadSpendingAlerts() }
                Task { await loadFixedExpenses(); await loadSavings() }
            }
        }
        .onChange(of: api.ledgerRevision) { _, _ in
            Task { await loadSummary(); await loadConfiguration() }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .salary: PlanSalaryEditor(api: api, state: salaryEditor)
            case .income: LedgerTransactionEditor(api: api, initialType: .income) { activeSheet = nil }
            case .ratios: PlanRatioEditor(api: api, state: ratioEditor)
            case .history: PlanHistoryView(api: api, history: history)
            case .guide:
                PlanPurposeGuide(ratios: configuration.error == nil && !configuration.loading
                    ? configuration.value?.config.ratiosBps : nil)
            }
        }
    }

    private func heroSummaryCard(palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heroAmount(palette: palette).fixedSize(horizontal: true, vertical: true)
                    Spacer(minLength: 0)
                    PlanWalletIllustration(palette: palette)
                }
                heroAmount(palette: palette)
            }
            Text("把收入按比例分成四份。记支出时选「资金用途」，就能看到每份还剩多少。")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)

            let actions = dynamicTypeSize >= .xxxLarge
                ? AnyLayout(VStackLayout(spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))
            actions {
                incomeButton
                Button { activeSheet = .guide } label: {
                    Label("怎么用", systemImage: "questionmark.circle")
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.96))
                .accessibilityLabel("四用途怎么用")
                .accessibilityIdentifier("plan.guide")
            }
            .font(.subheadline.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            LinearGradient(colors: palette.widgetGradient, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.22 : 0.10), radius: 14, y: 6)
    }

    private func heroAmount(palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let value = summary.value {
                if value.isEmpty {
                    Text("还没有分配记录").font(.subheadline)
                    Text("从第一笔工资开始").font(.title2.bold())
                } else {
                    let balance = value.combinedBalance
                    Text(value.coverage.complete ? "余额合计 · 跨月保留" : "暂计余额 · 仅含已归类部分")
                        .font(.subheadline.weight(.medium))
                    PlanMoneyText(
                        cents: balance,
                        font: .system(.largeTitle, design: .rounded).weight(.bold),
                        color: balance < 0
                            ? palette.readableTint(palette.warningTint, on: palette.widgetGradient[0], minimumContrast: 4.5)
                            : .white
                    )
                }
            } else if summary.error != nil {
                Text("暂时无法读取余额").font(.headline)
            } else {
                ProgressView("正在读取余额…").tint(.white)
            }
        }
        .foregroundStyle(.white)
    }

    private var incomeButton: some View {
        Menu {
            Button { activeSheet = .salary } label: {
                Label("记工资并分配", systemImage: "banknote")
            }
            Button { activeSheet = .income } label: {
                Label("记普通收入", systemImage: "plus.rectangle")
            }
        } label: {
            Label("新增收入", systemImage: "plus.circle.fill")
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.white, in: Capsule())
        }.accessibilityLabel("新增收入").accessibilityIdentifier("plan.addIncome")
    }

    private func historyButton(palette: AppThemePalette) -> some View {
        Button { activeSheet = .history } label: {
            HStack(spacing: 4) {
                Text("分配与核对")
                Image(systemName: "chevron.right").font(.caption2.bold())
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(palette.readableTint(palette.accent, on: palette.canvas, minimumContrast: 4.5))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("plan.history")
    }

    private var sectionHeadingLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
    }

    private func purposeSection(_ value: LedgerFundSummary, palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeadingLayout {
                Text(value.purposeSectionTitle)
                    .font(.headline.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                historyButton(palette: palette)
            }
            let grid = dynamicTypeSize >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 12))
                : AnyLayout(PlanFundGridLayout(spacing: 12))
            grid {
                ForEach(LedgerPurpose.allCases) { purpose in
                    NavigationLink {
                        LedgerFundDetailView(api: api, purpose: purpose, summary: value)
                    } label: {
                        fundCard(purpose, summary: value, palette: palette)
                    }
                    .buttonStyle(SpringCardButtonStyle())
                    .accessibilityLabel(purpose.title + "，" + purpose.examples)
                    .accessibilityValue(value.purposeBalanceDescription(purpose))
                    .accessibilityHint("查看累计收入、支出与相关记录")
                    .accessibilityIdentifier("plan.purpose." + purpose.rawValue)
                }
            }
        }
    }

    private func fundCard(_ purpose: LedgerPurpose, summary: LedgerFundSummary, palette: AppThemePalette) -> some View {
        let color = palette.purposeColor(purpose)
        let balance = summary.balances[purpose]
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: purpose.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.readableTint(color, on: color.opacity(0.18), minimumContrast: 4))
                    .frame(width: 30, height: 30)
                    .background(color.opacity(0.15), in: Circle())
                Text(purpose.title)
                    .font(.subheadline.bold()).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.caption2.bold()).foregroundStyle(.secondary)
            }
            Text(purpose.examples)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !summary.isEmpty {
                PlanMoneyText(
                    cents: balance,
                    font: .system(.title3, design: .rounded).weight(.bold),
                    color: balance < 0 ? palette.warningTint : .primary
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .background(
            LinearGradient(colors: [color.opacity(palette.isDark ? 0.10 : 0.07), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: shape
        )
        .background(palette.cardSurface, in: shape)
        .overlay(shape.strokeBorder(palette.cardBorder, lineWidth: 0.75))
    }

    private func ratioCard(_ value: LedgerFundConfiguration, palette: AppThemePalette) -> some View {
        LedgerCard {
            sectionHeadingLayout {
                LedgerSectionHeading(title: "收入分配比例")
                Button { activeSheet = .ratios } label: {
                    Label("调整", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.accentSoft, in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.94))
                .accessibilityLabel("调整收入分配比例")
                .accessibilityIdentifier("plan.editRatios")
            }

            SegmentedRatioBar(
                segments: LedgerPurpose.allCases.map { purpose in
                    let bps = value.config.ratiosBps[purpose]
                    return RatioSegment(
                        id: "ratio-\(purpose.rawValue)",
                        label: purpose.title,
                        value: Double(max(0, bps)),
                        detail: LedgerFormat.ratio(bps: bps),
                        color: palette.purposeColor(purpose)
                    )
                },
                barHeight: 10,
                showLegend: dynamicTypeSize < .xxLarge,
                showPercentBadge: false
            )
            .accessibilityHidden(dynamicTypeSize >= .xxLarge)

            if dynamicTypeSize >= .xxLarge {
                PlanRatioRows(ratios: value.config.ratiosBps)
            }

            Text("调整只影响今后的分配，已确认的金额保持不变。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func historyReferenceCard(palette: AppThemePalette) -> some View {
        LedgerCard {
            LedgerSectionHeading(title: "历史参考", subtitle: "旧计划与分类预算单独展示，不叠加到四用途资金余额")
            VStack(spacing: 8) {
                NavigationLink { LedgerMonthlyPlanView(api: api) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "calendar")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.accent)
                        Text("旧月计划").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(13)
                    .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.98))

                NavigationLink { LedgerBudgetView(api: api) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.readableTint(palette.chartPalette[2], on: palette.elevatedRow))
                        Text("旧分类预算").font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(13)
                    .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.98))
            }
        }
    }

    private func coverageNotice(_ coverage: LedgerFundSummary.Coverage, palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) { coverageExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.warningTint)
                    Text(coverage.reviewTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.warningTint)
                    Spacer()
                    Image(systemName: coverageExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(coverage.reviewTitle)
            .accessibilityValue(coverageExpanded ? "已展开" : "已收起")
            .accessibilityHint(coverageExpanded ? "收起核对项目" : "展开核对项目")

            if coverageExpanded {
                Text("以下记录尚未计入余额，请核对分配或补选用途。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(spacing: 8) {
                    if coverage.unallocatedSalaryCount > 0 {
                        Button { activeSheet = .history } label: {
                            coverageRow(
                                symbol: "banknote.fill",
                                text: "待分配工资 \(coverage.unallocatedSalaryCount) 笔 · " + LedgerFormat.wrappingMoney(coverage.unallocatedSalaryCents),
                                action: "去核对",
                                palette: palette
                            )
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                    }
                    if coverage.unassignedTransactionCount > 0 {
                        NavigationLink { LedgerUnclassifiedBillsView(api: api) } label: {
                            coverageRow(
                                symbol: "tray.full.fill",
                                text: "未归类账单 \(coverage.unassignedTransactionCount) 笔 · " + LedgerFormat.wrappingMoney(coverage.unassignedTransactionCents),
                                action: "选用途",
                                detail: "支出补选用途，普通收入可以按比例拆四份。",
                                palette: palette
                            )
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                    }
                    if coverage.invalidRefundCount > 0 {
                        NavigationLink { LedgerUnallocatedRefundView(api: api) } label: {
                            coverageRow(
                                symbol: "arrow.uturn.backward.circle.fill",
                                text: "退款待核对 \(coverage.invalidRefundCount) 笔 · " + LedgerFormat.wrappingMoney(coverage.unresolvedRefundCents),
                                action: "去分配",
                                detail: "按当前比例分配这笔退款，原支出金额不变。",
                                palette: palette
                            )
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                    }
                    if coverage.unknownUnallocatedSalaryCount > 0 {
                        Text("另有 \(coverage.unknownUnallocatedSalaryCount) 笔工资金额需要核对")
                            .font(.caption)
                            .foregroundStyle(palette.warningTint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if coverage.issueCount > 0 {
                        Text("其他待核对项 \(coverage.issueCount) 项")
                            .font(.caption)
                            .foregroundStyle(palette.warningTint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, coverageExpanded ? 14 : 0)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.warningTint.opacity(0.32), lineWidth: 1)
        )
    }

    private func coverageRow(symbol: String, text: String, action: String, detail: String? = nil, palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(palette.warningTint)
                Text(text)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Text(action)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.warningTint)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
    }

    private func loadSpendingAlerts() async {
        await spendingAlerts.load { try await SpendingAlertsPage.fetch(api: api, scope: accountScope) }
    }

    private func loadFixedExpenses() async {
        await fixedExpenses.load {
            do {
                let book: FixedExpenseBook = try await api.request(FixedExpenseBook.path, expectedStatus: 200)
                guard book.valid else { throw LedgerDataError.invalidResponse }
                return book
            } catch let error as APIError where error.status == 404 {
                throw APIError(status: 404, code: "UNAVAILABLE", message: "请升级服务端后查看固定支出。")
            }
        }
    }

    private func loadSavings() async {
        await savings.load {
            let book: SavingsGoalBook = try await api.request(SavingsGoalBook.path, expectedStatus: 200)
            guard book.valid else { throw LedgerDataError.invalidResponse }
            return book
        }
    }

    private func loadSummary() async {
        await summary.load {
            let result: LedgerFundSummary = try await api.request("/financial-funds/summary")
            try result.validate()
            return result
        }
    }
    private func loadConfiguration() async {
        await configuration.load {
            let result: LedgerFundConfiguration = try await api.request("/financial-funds/config")
            try result.validate()
            return result
        }
    }
}

@MainActor struct LedgerBudgetView: View {
    @ObservedObject var api: APIClient
    @StateObject private var resource = LedgerResource<LedgerBudgetOverview>()
    var body: some View {
        List {
            Section {
                Text("旧分类预算口径，作为独立参考；不计入四用途资金余额。")
                    .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
            }
            if let value = resource.value {
                Section("服务器返回的预算概览") {
                    LedgerFieldRow(title: "预算总额", value: LedgerFormat.money(value.totalBudgetCents)).jizhangThemedRow()
                    LedgerFieldRow(title: "已支出", value: LedgerFormat.money(value.totalSpentCents)).jizhangThemedRow()
                    LedgerFieldRow(title: "旧结余池", value: LedgerFormat.money(value.carryoverPoolCents)).jizhangThemedRow()
                }
                if !value.hasBudget {
                    LedgerEmptyView(title: "尚未建立旧分类预算", message: "四用途资金仍可在计划首页独立查看。", symbol: "square.stack.3d.up").jizhangThemedRow()
                }
                ForEach(value.modules) { module in
                    Section(module.categoryName) {
                        LedgerFieldRow(title: "预算", value: LedgerFormat.money(module.budgetCents)).jizhangThemedRow()
                        LedgerFieldRow(title: "支出", value: LedgerFormat.money(module.spentCents)).jizhangThemedRow()
                        LedgerFieldRow(title: "剩余", value: LedgerFormat.money(module.remainingCents)).jizhangThemedRow()
                    }
                }
            } else if resource.loading { LedgerLoadingView().jizhangThemedRow() }
            if let error = resource.error {
                LedgerErrorView(message: error, showingPrevious: resource.value != nil) { Task { await load() } }.jizhangThemedRow()
            }
        }.jizhangThemedList().navigationTitle("旧分类预算").navigationBarTitleDisplayMode(.inline)
            .task { await load() }.refreshable { await load() }
            .onChange(of: api.ledgerRevision) { _, _ in Task { await load() } }
    }
    private func load() async { await resource.load { try await api.request("/budget/overview") } }
}

@MainActor struct LedgerMonthlyPlanView: View {
    @ObservedObject var api: APIClient
    @StateObject private var resource = LedgerResource<LedgerMonthlyPlan>()
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            Section {
                Text("展示服务器当前冻结区间内的旧月计划，独立于四用途累计资金。")
                    .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
            }
            if let value = resource.value {
                if value.state == .ready, let summary = value.summary, let window = value.window {
                    Section(window.label) {
                        LedgerFieldRow(title: "消费预算", value: LedgerFormat.money(summary.consumptionBudgetCents)).jizhangThemedRow()
                        LedgerFieldRow(title: "已确认净消费", value: LedgerFormat.money(summary.confirmedNetSpentCents)).jizhangThemedRow()
                        LedgerFieldRow(title: "还能花", value: summary.displayRemainingCents.map { LedgerFormat.money($0) } ?? "待核对").jizhangThemedRow()
                    }
                    if summary.status == .reviewRequired {
                        Text("存在未归类或待核对的消费、退款，暂不展示精确剩余额度。")
                            .font(.footnote).foregroundStyle(palette.warningTint).jizhangThemedRow()
                    }
                } else {
                    LedgerEmptyView(title: value.state == .disabled ? "旧月计划未启用" : "当前没有旧月计划", message: "四用途资金可在计划首页查看，不需要创建月度周期。", symbol: "calendar").jizhangThemedRow()
                }
            } else if resource.loading { LedgerLoadingView().jizhangThemedRow() }
            if let error = resource.error {
                LedgerErrorView(message: error, showingPrevious: resource.value != nil) { Task { await load() } }.jizhangThemedRow()
            }
        }.jizhangThemedList().navigationTitle("旧月计划").navigationBarTitleDisplayMode(.inline)
            .task { await load() }.refreshable { await load() }
            .onChange(of: api.ledgerRevision) { _, _ in Task { await load() } }
    }
    private func load() async {
        await resource.load {
            let result: LedgerMonthlyPlan = try await api.request("/monthly-plan")
            try result.validate()
            return result
        }
    }
}
