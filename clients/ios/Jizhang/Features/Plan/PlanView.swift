import SwiftUI

@MainActor struct PlanView: View {
    @ObservedObject var api: APIClient
    @StateObject private var summary = LedgerResource<LedgerFundSummary>()
    @StateObject private var configuration = LedgerResource<LedgerFundConfiguration>()
    @StateObject private var incomeEditor = PlanEditorState()
    @StateObject private var ratioEditor = PlanEditorState()
    @StateObject private var history = PlanHistoryStore()
    @State private var activeSheet: EditorSheet?
    @State private var coverageExpanded = true

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    private enum EditorSheet: String, Identifiable {
        case income, ratios, history
        var id: String { rawValue }
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 152, subtitle: "为生活留足空间，也为未来做好准备。")

                VStack(alignment: .leading, spacing: 18) {
                    heroSummaryCard(palette: palette)
                        .staggeredAppear(index: 0)

                    if let value = summary.value {
                        if !value.coverage.complete {
                            coverageNotice(value.coverage, palette: palette)
                                .staggeredAppear(index: 1)
                        }
                        fourPurposeGrid(value, palette: palette)
                            .staggeredAppear(index: 2)
                        Text("更新于 " + LedgerFormat.date(value.asOf, time: true))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    } else if summary.loading {
                        LedgerCard { LedgerLoadingView(title: "正在读取四用途资金…") }
                    }

                    if let error = summary.error {
                        LedgerErrorView(message: error, showingPrevious: summary.value != nil) { Task { await loadSummary() } }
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
                }
                .padding(.horizontal, 18)
                .padding(.top, -58)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("计划")
        .task { await loadSummary() }
        .task { await loadConfiguration() }
        .refreshable { await loadSummary(); await loadConfiguration() }
        .onChange(of: api.ledgerRevision) { _, _ in
            Task { await loadSummary(); await loadConfiguration() }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .income: PlanIncomeEditor(api: api, state: incomeEditor)
            case .ratios: PlanRatioEditor(api: api, state: ratioEditor)
            case .history: PlanHistoryView(api: api, history: history)
            }
        }
    }

    private func heroSummaryCard(palette: AppThemePalette) -> some View {
        HeroOverviewCard {
            HStack(alignment: .center) {
                Text("四用途资金池")
                    .font(.subheadline.weight(.bold))
                Spacer()
                StatusBadgePill(title: "持续结转", color: palette.accent)
            }

            if let value = summary.value {
                let combinedBalance = LedgerPurpose.allCases.reduce(Int64(0)) { $0 + value.balances[$1] }
                VStack(alignment: .leading, spacing: 4) {
                    Text(value.coverage.complete ? "四用途结转合计" : "已归类部分合计")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    RollingMoneyText(
                        text: LedgerFormat.money(combinedBalance),
                        font: .system(size: 32, weight: .bold, design: .rounded),
                        color: combinedBalance < 0 ? palette.warningTint : .primary,
                        minimumScaleFactor: 0.55
                    )
                }

                SegmentedRatioBar(
                    segments: LedgerPurpose.allCases.map { purpose in
                        let cents = value.balances[purpose]
                        return RatioSegment(
                            id: purpose.rawValue,
                            label: purpose.title,
                            value: Double(max(0, cents)),
                            detail: LedgerFormat.money(cents),
                            color: palette.purposeColor(purpose)
                        )
                    },
                    barHeight: 11,
                    showLegend: true
                )
            } else {
                Text("工资在这里按当前比例自动拆到四用途，余额跨月持续结转不归零。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button { activeSheet = .income } label: {
                    Label("新增收入分配", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.pillActiveForeground)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(palette.pillActiveBackground, in: Capsule())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.96))
                .accessibilityIdentifier("plan.addIncome")

                Button { activeSheet = .history } label: {
                    Label("分配与核对", systemImage: "list.bullet.clipboard")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(palette.elevatedRow, in: Capsule())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.96))
                .accessibilityIdentifier("plan.history")
            }

            Text("工资按当前比例拆四份；工资以外的收入仍记账单，选择计入哪一类。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func fourPurposeGrid(_ value: LedgerFundSummary, palette: AppThemePalette) -> some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(LedgerPurpose.allCases) { purpose in
                NavigationLink {
                    LedgerFundDetailView(api: api, purpose: purpose, summary: value)
                } label: {
                    fundCard(purpose, summary: value, palette: palette)
                }
                .buttonStyle(SpringCardButtonStyle())
            }
        }
    }

    private func fundCard(_ purpose: LedgerPurpose, summary: LedgerFundSummary, palette: AppThemePalette) -> some View {
        let color = palette.purposeColor(purpose)
        let balance = summary.balances[purpose]
        let funded = summary.totals.funded[purpose]
        let spent = summary.totals.grossSpent[purpose]
        let remainingRatio = funded > 0 ? max(0, min(1, Double(balance) / Double(funded))) : 0

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                LedgerSymbol(name: purpose.symbol, color: color)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(purpose.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Text(summary.coverage.complete ? "当前可用" : "暂计余额")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            RollingMoneyText(
                text: LedgerFormat.money(balance),
                font: .system(.title3, design: .rounded).weight(.bold),
                color: balance < 0 ? palette.warningTint : .primary,
                minimumScaleFactor: 0.55
            )
            CursorProgressBar(progress: remainingRatio, tint: color, height: 6, showCursor: true)
            VStack(alignment: .leading, spacing: 2) {
                Text("已分配 " + LedgerFormat.money(funded))
                Text("已支出 " + LedgerFormat.money(spent))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.20 : 0.04), radius: 12, y: 5)
    }

    private func ratioCard(_ value: LedgerFundConfiguration, palette: AppThemePalette) -> some View {
        LedgerCard {
            HStack(alignment: .center) {
                LedgerSectionHeading(title: "收入分配比例", subtitle: "当前设置用于之后的收入分配")
                Button { activeSheet = .ratios } label: {
                    Label("调整", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.accentSoft, in: Capsule())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.94))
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
                showLegend: true
            )

            Text("已有分配以确认时的记录为准，不会随当前比例重新计算。")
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
                            .foregroundStyle(palette.chartPalette[2])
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
                withAnimation(AppMotion.snappy) { coverageExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.warningTint)
                    Text("智能发现 · 部分资金待核对")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.warningTint)
                    Spacer()
                    Image(systemName: coverageExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if coverageExpanded {
                Text("下面的余额仅反映已归类部分，完成核对后即可看到完整可用额度。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(spacing: 8) {
                    if coverage.unallocatedSalaryCount > 0 {
                        Button { activeSheet = .history } label: {
                            coverageRow(
                                symbol: "banknote.fill",
                                text: "待分配工资 \(coverage.unallocatedSalaryCount) 笔 · " + LedgerFormat.money(coverage.unallocatedSalaryCents),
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
                                text: "未归类账单 \(coverage.unassignedTransactionCount) 笔 · " + LedgerFormat.money(coverage.unassignedTransactionCents),
                                action: "选用途",
                                detail: "工资以外的收入和退款按当前比例拆四份，不进工资记录。",
                                palette: palette
                            )
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                    }
                    if coverage.invalidRefundCount > 0 {
                        NavigationLink { LedgerUnallocatedRefundView(api: api) } label: {
                            coverageRow(
                                symbol: "arrow.uturn.backward.circle.fill",
                                text: "退款待核对 \(coverage.invalidRefundCount) 笔 · " + LedgerFormat.money(coverage.unresolvedRefundCents),
                                action: "去分配",
                                detail: "退款也按当前比例拆进四用途，不会记成工资。",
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
        .padding(18)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(palette.warningTint.opacity(0.32), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.22 : 0.045), radius: 14, y: 6)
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
    let api: APIClient
    @StateObject private var resource = LedgerResource<LedgerBudgetOverview>()
    var body: some View {
        List {
            Section {
                Text("旧分类预算口径，作为独立参考；不计入四用途资金余额。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let value = resource.value {
                Section("服务器返回的预算概览") {
                    LedgerFieldRow(title: "预算总额", value: LedgerFormat.money(value.totalBudgetCents))
                    LedgerFieldRow(title: "已支出", value: LedgerFormat.money(value.totalSpentCents))
                    LedgerFieldRow(title: "旧结余池", value: LedgerFormat.money(value.carryoverPoolCents))
                }
                if !value.hasBudget {
                    LedgerEmptyView(title: "尚未建立旧分类预算", message: "四用途资金仍可在计划首页独立查看。", symbol: "square.stack.3d.up")
                }
                ForEach(value.modules) { module in
                    Section(module.categoryName) {
                        LedgerFieldRow(title: "预算", value: LedgerFormat.money(module.budgetCents))
                        LedgerFieldRow(title: "支出", value: LedgerFormat.money(module.spentCents))
                        LedgerFieldRow(title: "剩余", value: LedgerFormat.money(module.remainingCents))
                    }
                }
            } else if resource.loading { LedgerLoadingView() }
            if let error = resource.error {
                LedgerErrorView(message: error, showingPrevious: resource.value != nil) { Task { await load() } }
            }
        }.navigationTitle("旧分类预算").navigationBarTitleDisplayMode(.inline)
            .task { await load() }.refreshable { await load() }
    }
    private func load() async { await resource.load { try await api.request("/budget/overview") } }
}

@MainActor struct LedgerMonthlyPlanView: View {
    let api: APIClient
    @StateObject private var resource = LedgerResource<LedgerMonthlyPlan>()
    var body: some View {
        List {
            Section {
                Text("展示服务器当前冻结区间内的旧月计划，独立于四用途累计资金。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let value = resource.value {
                if value.state == .ready, let summary = value.summary, let window = value.window {
                    Section(window.label) {
                        LedgerFieldRow(title: "消费预算", value: LedgerFormat.money(summary.consumptionBudgetCents))
                        LedgerFieldRow(title: "已确认净消费", value: LedgerFormat.money(summary.confirmedNetSpentCents))
                        LedgerFieldRow(title: "还能花", value: summary.displayRemainingCents.map { LedgerFormat.money($0) } ?? "待核对")
                    }
                    if summary.status == .reviewRequired {
                        Text("存在未归类或待核对的消费、退款，暂不展示精确剩余额度。")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } else {
                    LedgerEmptyView(title: value.state == .disabled ? "旧月计划未启用" : "当前没有旧月计划", message: "四用途资金可在计划首页查看，不需要创建月度周期。", symbol: "calendar")
                }
            } else if resource.loading { LedgerLoadingView() }
            if let error = resource.error {
                LedgerErrorView(message: error, showingPrevious: resource.value != nil) { Task { await load() } }
            }
        }.navigationTitle("旧月计划").navigationBarTitleDisplayMode(.inline)
            .task { await load() }.refreshable { await load() }
    }
    private func load() async {
        await resource.load {
            let result: LedgerMonthlyPlan = try await api.request("/monthly-plan")
            try result.validate()
            return result
        }
    }
}
