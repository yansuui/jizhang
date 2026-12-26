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
    static func money(_ cents: Int64, hidden: Bool) -> String {
        hidden ? "••••" : LedgerFormat.money(cents)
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
    @StateObject private var balances = LedgerResource<LedgerBalances>()
    @StateObject private var month = LedgerResource<LedgerTrend>()
    @StateObject private var recent = LedgerResource<LedgerRecentData>()
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @State private var selectedBill: LedgerBillSelection?
    @State private var showingBillOCR = false

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var balanceHidden: Bool { privacy.isBalanceHidden }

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
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingBillOCR = true } label: {
                        Label("图片识账", systemImage: "doc.text.viewfinder")
                    }
                    .accessibilityLabel("图片识账")
                }
                if let onRecord {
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
            .task(id: api.ledgerRevision) { await loadBalances() }
            .task(id: api.ledgerRevision) { await loadMonth() }
            .task(id: api.ledgerRevision) { await loadRecent() }
    }

    /// 首页「最近账单」与账单页共用同一张弹窗卡片：不推入新页面，不丢失当前滚动与查询。
    private var scroll: some View {
        let palette = preset.palette(for: colorScheme)
        return ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 44, subtitle: "把每一笔，记在心里。")

                VStack(alignment: .leading, spacing: 14) {
                    balanceSection(palette: palette)
                        .staggeredAppear(index: 0)
                    monthSection(palette: palette)
                        .staggeredAppear(index: 1)
                    quickGrid(palette: palette)
                        .staggeredAppear(index: 2)
                    recentSection(palette: palette)
                        .staggeredAppear(index: 3)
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

    @ViewBuilder
    private func balanceSection(palette: AppThemePalette) -> some View {
        if let value = balances.value {
            let ratios = HomePrivacyPresentation.assetRatios(
                assets: value.totalAssetsCents, liabilities: value.totalLiabilitiesCents, hidden: balanceHidden
            )

            HeroOverviewCard {
                HStack(alignment: .center) {
                    HStack(spacing: 8) {
                        Text("资产总览")
                            .font(.subheadline.weight(.bold))
                        StatusBadgePill(title: "\(value.items.count) 个账户", color: palette.accent)
                    }
                    Spacer()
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
                    .accessibilityLabel(balanceHidden ? "显示余额" : "隐藏余额")
                    .accessibilityIdentifier("home-balance-privacy")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("账户总余额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    RollingMoneyText(
                        text: HomePrivacyPresentation.money(value.totalBalanceCents, hidden: balanceHidden),
                        font: .system(size: 34, weight: .bold, design: .rounded),
                        color: .primary,
                        minimumScaleFactor: 0.75
                    )
                    .lineLimit(1)
                    .layoutPriority(1)
                    .privacySensitive()
                    .accessibilityLabel("账户总余额")
                    .accessibilityValue(balanceHidden ? "金额已隐藏" : LedgerFormat.money(value.totalBalanceCents))
                }

                Divider().opacity(0.6)

                HStack(spacing: 16) {
                    assetSubColumn(
                        title: "总资产",
                        value: HomePrivacyPresentation.money(value.totalAssetsCents, hidden: balanceHidden),
                        progress: ratios.assets,
                        tint: balanceHidden ? Color.secondary : palette.chartPalette[0]
                    )
                    assetSubColumn(
                        title: "总负债",
                        value: HomePrivacyPresentation.money(value.totalLiabilitiesCents, hidden: balanceHidden),
                        progress: ratios.liabilities,
                        tint: balanceHidden ? Color.secondary : palette.chartPalette[1]
                    )
                }

                if !value.items.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(Array(value.items.prefix(3).enumerated()), id: \.element.id) { index, account in
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(AccountBrandColor.color(name: account.name, type: account.type, fallbackIndex: index, palette: palette))
                                    .frame(width: 8, height: 8)
                                Text(account.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(HomePrivacyPresentation.money(account.balanceCents, hidden: balanceHidden))
                                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .layoutPriority(1)
                                    .privacySensitive()
                                    .accessibilityLabel("账户余额")
                                    .accessibilityValue(balanceHidden ? "金额已隐藏" : LedgerFormat.money(account.balanceCents))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }

                NavigationLink { LedgerAccountsView(api: api) } label: {
                    HStack {
                        Text("查看全部账户")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .transaction { transaction in
                if balanceHidden {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        } else if balances.loading {
            HeroOverviewCard { LedgerLoadingView(title: "正在读取账户余额…") }
        }
        if let error = balances.error {
            LedgerErrorView(message: error, showingPrevious: balances.value != nil) { Task { await loadBalances() } }
        }
    }

    private func assetSubColumn(title: String, value: String, progress: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            RollingMoneyText(
                text: value,
                font: .system(.subheadline, design: .rounded).weight(.bold),
                color: .primary,
                minimumScaleFactor: 0.75
            )
            .lineLimit(1)
            .layoutPriority(1)
            .privacySensitive()
            CursorProgressBar(progress: progress, tint: tint, height: 5, showCursor: false)
                .privacySensitive()
                .accessibilityHidden(balanceHidden)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func monthSection(palette: AppThemePalette) -> some View {
        if let point = month.value?.items.last {
            LedgerCard {
                HStack(alignment: .center) {
                    LedgerSectionHeading(
                        title: "本月收支",
                        subtitle: LedgerFormat.monthDisplay(point.month) + " · 收入包含工资与退款"
                    )
                    NavigationLink { LedgerStatisticsView(api: api) } label: {
                        HStack(spacing: 4) {
                            Text("统计").font(.caption.weight(.semibold))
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
                }
                HStack(spacing: 18) {
                    LedgerMetric(
                        title: "本月收入",
                        value: HomePrivacyPresentation.money(point.incomeCents, hidden: balanceHidden),
                        tint: balanceHidden ? Color.secondary : palette.incomeTint
                    )
                    .privacySensitive()
                    LedgerMetric(
                        title: "本月支出",
                        value: HomePrivacyPresentation.money(point.netExpenseCents, hidden: balanceHidden),
                        tint: balanceHidden ? Color.secondary : palette.expenseTint
                    )
                    .privacySensitive()
                }
                SegmentedRatioBar(
                    segments: [
                        RatioSegment(id: "income", label: "收入",
                                     value: HomePrivacyPresentation.chartValue(point.incomeCents, hidden: balanceHidden),
                                     detail: HomePrivacyPresentation.money(point.incomeCents, hidden: balanceHidden),
                                     color: balanceHidden ? Color.secondary : palette.incomeTint),
                        RatioSegment(id: "expense", label: "支出",
                                     value: HomePrivacyPresentation.chartValue(point.netExpenseCents, hidden: balanceHidden),
                                     detail: HomePrivacyPresentation.money(point.netExpenseCents, hidden: balanceHidden),
                                     color: balanceHidden ? Color.secondary : palette.expenseTint)
                    ],
                    barHeight: 10,
                    showLegend: false,
                    showPercentBadge: !balanceHidden
                )
                .opacity(balanceHidden ? 0.28 : 1)
                .privacySensitive()
            }
            .transaction { transaction in
                if balanceHidden {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        } else if month.loading {
            LedgerCard { LedgerLoadingView(title: "正在读取本月收支…") }
        } else if month.value != nil {
            LedgerCard { LedgerEmptyView(title: "暂无本月收支数据", symbol: "chart.bar") }
        }
        if let error = month.error {
            LedgerErrorView(message: error, showingPrevious: month.value != nil) { Task { await loadMonth() } }
        }
    }

    private func quickGrid(palette: AppThemePalette) -> some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            billsEntry {
                quickTile(
                    title: "全部账单",
                    subtitle: "按日查看每笔收支",
                    symbol: "list.bullet.rectangle",
                    color: palette.chartPalette[0],
                    palette: palette
                )
            }
            .buttonStyle(SpringCardButtonStyle())

            planEntry {
                quickTile(
                    title: "四用途资金",
                    subtitle: "结转余额与比例分配",
                    symbol: "square.grid.2x2.fill",
                    color: palette.chartPalette[2],
                    palette: palette
                )
            }
            .buttonStyle(SpringCardButtonStyle())

            NavigationLink { LedgerStatisticsView(api: api) } label: {
                quickTile(
                    title: "收支统计",
                    subtitle: "分类结构与月度趋势",
                    symbol: "chart.bar.xaxis",
                    color: palette.chartPalette[1],
                    palette: palette
                )
            }
            .buttonStyle(SpringCardButtonStyle())

            NavigationLink { LedgerItemsView(api: api) } label: {
                quickTile(
                    title: "物品陈列",
                    subtitle: "日均成本与贴纸柜",
                    symbol: "shippingbox.fill",
                    color: palette.chartPalette[3],
                    palette: palette
                )
            }
            .buttonStyle(SpringCardButtonStyle())
        }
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

    private func quickTile(
        title: String,
        subtitle: String,
        symbol: String,
        color: Color,
        palette: AppThemePalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                LedgerSymbol(name: symbol, color: color)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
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

    private func recentSection(palette: AppThemePalette) -> some View {
        LedgerCard {
            HStack(alignment: .center) {
                LedgerSectionHeading(title: "最近账单")
                billsEntry {
                    HStack(spacing: 4) {
                        Text("全部").font(.caption.weight(.semibold))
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
                .accessibilityLabel("全部账单")
            }
            if let value = recent.value {
                if value.items.isEmpty {
                    LedgerEmptyView(title: "还没有账单", message: "已有账单会同步显示在这里。", symbol: "list.bullet.rectangle")
                } else {
                    VStack(spacing: 0) {
                        ForEach(value.items) { transaction in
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
                            if transaction.id != value.items.last?.id {
                                Divider().padding(.leading, 54).opacity(0.6)
                            }
                        }
                    }
                }
            } else if recent.loading {
                LedgerLoadingView()
            }
            if let error = recent.error {
                LedgerErrorView(message: error, showingPrevious: recent.value != nil) { Task { await loadRecent() } }
            }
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
            async let page: LedgerPage<LedgerTransaction> = api.request("/transactions?limit=8&offset=0")
            async let metadata = LedgerMetadata.load(api: api)
            let (loadedPage, loadedMetadata) = try await (page, metadata)
            return LedgerRecentData(items: loadedPage.items, metadata: loadedMetadata)
        }
    }
}
