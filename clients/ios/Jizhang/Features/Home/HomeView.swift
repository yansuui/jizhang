import SwiftUI

private struct LedgerRecentData {
    let items: [LedgerTransaction]
    let metadata: LedgerMetadata
}

/// Persists Home screen balance masking across app restarts in `UserDefaults`.
@MainActor
final class HomePrivacyStore: ObservableObject {
    static let balanceHiddenStorageKey = "jizhang.home.balanceHidden"
    static let shared = HomePrivacyStore()

    @Published var isBalanceHidden: Bool {
        didSet {
            guard isBalanceHidden != oldValue else { return }
            defaults.set(isBalanceHidden, forKey: Self.balanceHiddenStorageKey)
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isBalanceHidden = defaults.bool(forKey: Self.balanceHiddenStorageKey)
    }

    func toggleBalanceHidden() {
        // Mask/unmask atomically. Numeric transitions and chart springs must not expose the
        // previous amount or interpolate its proportions while privacy is being enabled.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { isBalanceHidden.toggle() }
    }
}

/// Display-only privacy projection of authoritative server values, never an accounting total.
/// Hidden charts have fixed, neutral geometry even when the underlying amounts are zero or skewed.
enum HomePrivacyPresentation {
    static func money(_ cents: Int64, hidden: Bool, wrapping: Bool = false) -> String {
        if hidden { return "••••" }
        return wrapping ? LedgerFormat.wrappingMoney(cents) : LedgerFormat.money(cents)
    }

    static func chartValue(_ cents: Int64, hidden: Bool) -> Double {
        hidden ? 1 : Double(max(0, cents))
    }

    static func assetRatios(assets: Int64, liabilities: Int64, hidden: Bool) -> (assets: Double, liabilities: Double) {
        guard !hidden else { return (0.5, 0.5) }
        // Convert each operand before adding so two large Int64 totals cannot overflow.
        let assetMagnitude = Double(max(0, assets))
        let liabilityMagnitude = Double(max(0, liabilities))
        let total = assetMagnitude + liabilityMagnitude
        guard total > 0 else { return (0, 0) }
        return (assetMagnitude / total, liabilityMagnitude / total)
    }
}

@MainActor struct HomeView: View {
    @ObservedObject var api: APIClient
    let username: String
    var onRecord: (() -> Void)? = nil
    /// Lets sibling one-level entries（全部账单 / 四用途）switch the root tab instead of
    /// pushing a second copy of the tab page inside Home's navigation stack.
    var onSelectTab: ((JizhangTab) -> Void)? = nil
    var userID: String? = nil
    @State private var actionSelection = HomeQuickAction.defaults
    @State private var showingActionSettings = false
    @StateObject private var balances = LedgerResource<LedgerBalances>()
    @StateObject private var month = LedgerResource<LedgerTrend>()
    @StateObject private var recent = LedgerResource<LedgerRecentData>()
    @ObservedObject var privacy = HomePrivacyStore.shared
    @State private var selectedBill: LedgerBillSelection?
    @State private var showingBillOCR = false

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var balanceHidden: Bool { privacy.isBalanceHidden }
    private var actionPreferences: HomeQuickActionsPreferences {
        HomeQuickActionsPreferences(scope: HomeQuickActionsPreferences.scope(server: api.baseURL, userID: userID))
    }

    /// Keeps the compact action row balanced at 375pt while giving four actions enough room
    /// when accessibility text sizes make each label wider.
    static func quickActionColumnCount(actionCount: Int, dynamicTypeSize: DynamicTypeSize) -> Int {
        guard actionCount > 0 else { return 1 }
        if dynamicTypeSize.isAccessibilitySize && actionCount > 3 { return 2 }
        return actionCount
    }

    var body: some View {
        scroll
            .navigationTitle("首页")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink(value: HomeDestination.profile) {
                        ProfileAvatar(username: username, diameter: 32)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("我的")
                    .accessibilityHint("打开账本工具和设置")
                    .accessibilityIdentifier("home.profile")
                }
                if !actionSelection.contains(.image) { ToolbarItem(placement: .topBarTrailing) {
                    Button { showingBillOCR = true } label: {
                        Label("图片识账", systemImage: "doc.text.viewfinder")
                    }
                    .accessibilityLabel("图片识账")
                }
                }
                if let onRecord, !actionSelection.contains(.record) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: onRecord) {
                            Label("记一笔", systemImage: "plus.circle.fill")
                        }
                        .accessibilityLabel("记一笔收入或支出")
                    }
                }
            }
            .sheet(isPresented: $showingBillOCR) {
                NavigationStack {
                    BillImageImportView(api: api, isModal: true)
                }
            }
            .ledgerBillDetail(api: api, selection: $selectedBill, metadata: recent.value?.metadata ?? .empty)
            .sheet(isPresented: $showingActionSettings) {
                NavigationStack { HomeQuickActionsSettings(selection: $actionSelection) }
            }
            .task(id: actionPreferences.scope) { actionSelection = actionPreferences.load() }
            .onChange(of: actionSelection) { _, value in actionPreferences.save(value) }
            .task(id: api.ledgerRevision) { await loadBalances() }
            .task(id: api.ledgerRevision) { await loadMonth() }
            .task(id: api.ledgerRevision) { await loadRecent() }
    }

    /// 首页只保留账户状态、快捷操作和最近活动。详细统计与资金用途由专属页面承载。
    private var scroll: some View {
        let palette = preset.palette(for: colorScheme)
        return ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 28)

                VStack(alignment: .leading, spacing: 16) {
                    overviewSection(palette: palette)
                        .staggeredAppear(index: 0)
                    quickActions(palette: palette)
                        .staggeredAppear(index: 1)
                    if let bills = api.offlineBills {
                        HomePendingLinks(api: api, bills: bills, transfers: bills.transfers)
                    }
                    MonthlyBudgetSummary(api: api)
                    recentSection(palette: palette)
                        .staggeredAppear(index: 2)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .refreshable {
            async let balancesRefresh: Void = loadBalances()
            async let monthRefresh: Void = loadMonth()
            async let recentRefresh: Void = loadRecent()
            _ = await (balancesRefresh, monthRefresh, recentRefresh)
        }
    }

    private func selectBill(_ id: String) {
        withAnimation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion)) {
            selectedBill = LedgerBillSelection(id: id)
        }
    }

    private func overviewSection(palette: AppThemePalette) -> some View {
        HeroOverviewCard {
            HStack(spacing: 8) {
                Text("资产总览").font(.subheadline.weight(.bold))
                if let balance = balances.value {
                    StatusBadgePill(title: "\(balance.items.count) 个账户", color: palette.accent)
                }
                Spacer(minLength: 0)
                Button {
                    privacy.toggleBalanceHidden()
                } label: {
                    Image(systemName: balanceHidden ? "eye.slash.fill" : "eye.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(palette.elevatedRow, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.92))
                .accessibilityLabel(balanceHidden ? "显示金额" : "隐藏金额")
                .accessibilityIdentifier("home-balance-privacy")
            }

            if let balance = balances.value {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前余额").font(.caption).foregroundStyle(.secondary)
                    RollingMoneyText(
                        text: HomePrivacyPresentation.money(balance.totalBalanceCents, hidden: balanceHidden),
                        font: .system(size: 34, weight: .bold, design: .rounded),
                        color: .primary,
                        minimumScaleFactor: 0.75
                    )
                    .lineLimit(1)
                    .layoutPriority(1)
                    .privacySensitive()
                    .accessibilityLabel("当前余额")
                    .accessibilityValue(balanceHidden ? "金额已隐藏" : LedgerFormat.money(balance.totalBalanceCents))
                    if !balanceHidden && (balance.missingPriceCount ?? 0) > 0 {
                        Text("含缺价持仓，按剩余成本暂计。").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if balances.loading {
                LedgerLoadingView(title: "正在读取账户余额…")
            }
            if let error = balances.error {
                LedgerErrorView(message: error, showingPrevious: balances.value != nil) { Task { await loadBalances() } }
            }

            if let monthly = month.value?.items.last {
                Divider().opacity(0.6)
                monthMetrics(monthly, palette: palette)
                if let breakdown = monthly.breakdown {
                    LedgerIncomeBreakdownView(amounts: breakdown, hidden: balanceHidden, collapsible: true)
                        .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
                }
            } else if month.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取本月摘要…").font(.caption).foregroundStyle(.secondary)
                }
            }
            // The salary list and report remain reachable even if a summary failed.
            salaryLink(palette: palette)
            overviewLinks(palette: palette)
            if let error = month.error {
                LedgerErrorView(message: error, showingPrevious: month.value != nil) { Task { await loadMonth() } }
            }
        }
        .transaction { transaction in
            if balanceHidden {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private func monthMetrics(_ monthly: LedgerTrendPoint, palette: AppThemePalette) -> some View {
        let surplus = monthly.surplusCents ?? (monthly.incomeCents - monthly.netExpenseCents)
        let layout = dynamicTypeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            monthLink(monthly, .income, "本月收入", monthly.incomeCents, palette.incomeTint)
            monthLink(monthly, .expense, "原始支出", monthly.netExpenseCents, palette.expenseTint)
            monthLink(monthly, .cashflow, "本月结余", surplus, palette.accent)
        }
        .privacySensitive()
    }

    @ViewBuilder private func monthLink(_ point: LedgerTrendPoint, _ type: LedgerEntriesQuery.Filter,
                                        _ title: String, _ amount: Int64, _ tint: Color) -> some View {
        let metric = LedgerMetric(title: title, value: HomePrivacyPresentation.money(amount, hidden: balanceHidden),
                                  tint: balanceHidden ? .secondary : tint)
        if !balanceHidden, let query = point.ledgerQuery(type) {
            NavigationLink {
                LedgerEntriesView(api: api, query: query, expectedCents: amount).id(api.identity)
            } label: {
                metric.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看对应的本月明细")
        } else {
            metric
        }
    }

    private func salaryLink(palette: AppThemePalette) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text("本月收入含工资和退款")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            NavigationLink { LedgerSalariesView(api: api) } label: {
                Label("工资明细", systemImage: "banknote")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
            .accessibilityIdentifier("home.salaries")
        }
    }

    private func overviewLinks(palette: AppThemePalette) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            NavigationLink { LedgerAccountsView(api: api) } label: {
                HStack(spacing: 4) {
                    Text("查看全部账户")
                    Image(systemName: "chevron.right").font(.caption2.bold())
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            NavigationLink(value: HomeDestination.statistics) {
                HStack(spacing: 5) {
                    Image(systemName: "chart.bar.fill")
                    Text("收支统计")
                    Image(systemName: "chevron.right").font(.caption2.bold())
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("收支统计")
            .accessibilityIdentifier("home.statistics")
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
        .buttonStyle(.plain)
    }

    private func quickActions(palette: AppThemePalette) -> some View {
        let actions = actionSelection.filter { $0 != .record || onRecord != nil }
        let columnCount = Self.quickActionColumnCount(actionCount: actions.count, dynamicTypeSize: dynamicTypeSize)
        return VStack(spacing: 8) {
            HStack {
                Text("常用操作").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { showingActionSettings = true } label: {
                    Label("自定义", systemImage: "slider.horizontal.3").font(.caption).frame(minHeight: 44)
                }.accessibilityIdentifier("home.customizeActions")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columnCount), spacing: 8) {
                ForEach(actions) { action in
                    quickAction(action, palette: palette).buttonStyle(SpringCardButtonStyle(scale: 0.96))
                }
            }
        }
    }

    @ViewBuilder private func quickAction(_ action: HomeQuickAction, palette: AppThemePalette) -> some View {
        switch action {
        case .record:
            if let onRecord { Button(action: onRecord) { actionLabel(action, palette: palette) } }
        case .image:
            Button { showingBillOCR = true } label: { actionLabel(action, palette: palette) }.accessibilityLabel("图片识账")
        case .bills:
            billsEntry { actionLabel(action, palette: palette) }
        case .plan:
            planEntry { actionLabel(action, palette: palette) }
        case .statistics:
            NavigationLink(value: HomeDestination.statistics) { actionLabel(action, palette: palette) }
        case .items:
            NavigationLink(value: HomeDestination.items) { actionLabel(action, palette: palette) }
        }
    }

    private func actionLabel(_ action: HomeQuickAction, palette: AppThemePalette) -> some View {
        let index = HomeQuickAction.allCases.firstIndex(of: action) ?? 0
        return compactAction(title: action.title, symbol: action.symbol,
                             color: palette.chartPalette[index % palette.chartPalette.count], palette: palette)
    }

    private func compactAction(title: String, symbol: String, color: Color, palette: AppThemePalette) -> some View {
        VStack(spacing: 8) {
            LedgerSymbol(name: symbol, color: color)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 72)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    /// Standalone previews retain a usable destination; the app always switches the existing root.
    @ViewBuilder private func billsEntry<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        if let onSelectTab {
            Button { onSelectTab(.bills) } label: { label() }
        } else {
            NavigationLink { BillsView(api: api) } label: { label() }
        }
    }

    @ViewBuilder private func planEntry<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        if let onSelectTab {
            Button { onSelectTab(.plan) } label: { label() }
        } else {
            NavigationLink { PlanView(api: api) } label: { label() }
        }
    }

    @ViewBuilder
    private func recentSection(palette: AppThemePalette) -> some View {
        if let value = recent.value, !value.items.isEmpty {
            LedgerCard {
                HStack(alignment: .center) {
                    LedgerSectionHeading(title: "最近普通账单")
                    billsEntry {
                        HStack(spacing: 4) {
                            Text("查看全部").font(.caption.weight(.semibold))
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.accentSoft, in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SpringCardButtonStyle(scale: 0.94))
                    .accessibilityLabel("查看全部账单")
                }
                VStack(spacing: 0) {
                    ForEach(Array(value.items.prefix(5))) { transaction in
                        Button { selectBill(transaction.id) } label: {
                            LedgerTransactionRow(transaction: transaction, metadata: value.metadata, hideAmount: balanceHidden)
                                .privacySensitive()
                                .transaction { transaction in
                                    if balanceHidden {
                                        transaction.animation = nil
                                        transaction.disablesAnimations = true
                                    }
                                }
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.985))
                        if transaction.id != value.items.prefix(5).last?.id {
                            Divider().padding(.leading, 54).opacity(0.6)
                        }
                    }
                }
            }
        } else if recent.loading {
            LedgerCard { LedgerLoadingView(title: "正在读取最近账单…") }
        } else if let error = recent.error {
            LedgerErrorView(message: error, showingPrevious: recent.value != nil) { Task { await loadRecent() } }
        }
    }

    private func loadBalances() async {
        await balances.load { try await api.request("/accounts/balances") }
    }
    private func loadMonth() async {
        await month.load { try await api.request("/stats/monthly-trend?months=1") }
    }
    private func loadRecent() async {
        await recent.load {
            async let page: LedgerPage<LedgerTransaction> = api.request("/transactions?limit=5&offset=0")
            async let metadata = LedgerMetadata.load(api: api)
            let (loadedPage, loadedMetadata) = try await (page, metadata)
            return LedgerRecentData(items: loadedPage.items, metadata: loadedMetadata)
        }
    }
}

/// Observe both journals directly. Draft changes do not publish a server ledger revision.
/// Value navigation keeps the destination open even if the last item syncs in the meantime.
@MainActor private struct HomePendingLinks: View {
    let api: APIClient
    @ObservedObject var bills: LedgerOfflineBills
    @ObservedObject var transfers: LedgerTransferMutation

    var body: some View {
        let pending = bills.homePending(api: api)
        if pending.bills != nil || pending.transfers != nil {
            LedgerCard {
                VStack(spacing: 8) {
                    if let detail = pending.bills {
                        link("离线记账", detail, symbol: "tray.full", destination: .offlineBills)
                    }
                    if pending.bills != nil && pending.transfers != nil { Divider() }
                    if let detail = pending.transfers {
                        link("离线转账", detail, symbol: "arrow.left.arrow.right", destination: .offlineTransfers)
                    }
                }
            }
            .accessibilityIdentifier("home.pending")
        }
    }

    private func link(_ title: String, _ detail: String, symbol: String, destination: HomeDestination) -> some View {
        NavigationLink(value: destination) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
