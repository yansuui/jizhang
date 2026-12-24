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
        isBalanceHidden.toggle()
    }
}

@MainActor struct HomeView: View {
    @ObservedObject var api: APIClient
    var onRecord: (() -> Void)? = nil
    @StateObject private var balances = LedgerResource<LedgerBalances>()
    @StateObject private var month = LedgerResource<LedgerTrend>()
    @StateObject private var recent = LedgerResource<LedgerRecentData>()
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @State private var selectedBill: LedgerBillSelection?
    @State private var showingBillOCR = false

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    private var balanceHidden: Bool { privacy.isBalanceHidden }

    var body: some View {
        scroll
            .navigationTitle("首页")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingBillOCR = true } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text.viewfinder")
                            Text("识图")
                        }
                        .font(.subheadline.weight(.medium))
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
                .padding(.top, -10)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .refreshable {
            await loadBalances()
            await loadMonth()
            await loadRecent()
        }
    }

    private func selectBill(_ id: String) {
        withAnimation(AppMotion.snappy) {
            selectedBill = LedgerBillSelection(id: id)
        }
    }

    @ViewBuilder
    private func balanceSection(palette: AppThemePalette) -> some View {
        if let value = balances.value {
            let totalMagnitude = Double(max(0, value.totalAssetsCents) + max(0, value.totalLiabilitiesCents))
            let assetRatio = totalMagnitude > 0 ? Double(max(0, value.totalAssetsCents)) / totalMagnitude : 0
            let liabilityRatio = totalMagnitude > 0 ? Double(max(0, value.totalLiabilitiesCents)) / totalMagnitude : 0

            HeroOverviewCard {
                HStack(alignment: .center) {
                    HStack(spacing: 8) {
                        Text("资产总览")
                            .font(.subheadline.weight(.bold))
                        StatusBadgePill(title: "\(value.items.count) 个账户", color: palette.accent)
                    }
                    Spacer()
                    Button {
                        withAnimation(AppMotion.snappy) {
                            privacy.toggleBalanceHidden()
                        }
                    } label: {
                        Image(systemName: balanceHidden ? "eye.slash.fill" : "eye.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 32)
                            .background(palette.elevatedRow, in: Capsule())
                    }
                    .buttonStyle(SpringCardButtonStyle(scale: 0.92))
                    .accessibilityLabel(balanceHidden ? "显示余额" : "隐藏余额")
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("账户总余额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    RollingMoneyText(
                        text: balanceHidden ? "••••••" : LedgerFormat.money(value.totalBalanceCents),
                        font: .system(size: 34, weight: .bold, design: .rounded),
                        color: .primary,
                        minimumScaleFactor: 0.55
                    )
                    .privacySensitive()
                }

                Divider().opacity(0.6)

                HStack(spacing: 16) {
                    assetSubColumn(
                        title: "总资产",
                        value: balanceHidden ? "••••" : LedgerFormat.money(value.totalAssetsCents),
                        progress: assetRatio,
                        tint: palette.chartPalette[0]
                    )
                    assetSubColumn(
                        title: "总负债",
                        value: balanceHidden ? "••••" : LedgerFormat.money(value.totalLiabilitiesCents),
                        progress: liabilityRatio,
                        tint: palette.chartPalette[1]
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
                                Text(balanceHidden ? "••••" : LedgerFormat.money(account.balanceCents))
                                    .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                    .monospacedDigit()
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
                    .padding(.top, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                minimumScaleFactor: 0.7
            )
            CursorProgressBar(progress: progress, tint: tint, height: 5, showCursor: false)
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
                    }
                    .buttonStyle(SpringCardButtonStyle(scale: 0.94))
                }
                HStack(spacing: 18) {
                    LedgerMetric(
                        title: "本月收入",
                        value: balanceHidden ? "••••" : LedgerFormat.money(point.incomeCents),
                        tint: balanceHidden ? Color.secondary : palette.incomeTint
                    )
                    .privacySensitive()
                    LedgerMetric(
                        title: "本月支出",
                        value: balanceHidden ? "••••" : LedgerFormat.money(point.netExpenseCents),
                        tint: balanceHidden ? Color.secondary : palette.expenseTint
                    )
                    .privacySensitive()
                }
                SegmentedRatioBar(
                    segments: [
                        RatioSegment(id: "income", label: "收入",
                                     value: balanceHidden ? 1 : Double(max(0, point.incomeCents)),
                                     detail: balanceHidden ? "••••" : LedgerFormat.money(point.incomeCents),
                                     color: palette.incomeTint),
                        RatioSegment(id: "expense", label: "支出",
                                     value: balanceHidden ? 1 : Double(max(0, point.netExpenseCents)),
                                     detail: balanceHidden ? "••••" : LedgerFormat.money(point.netExpenseCents),
                                     color: palette.expenseTint)
                    ],
                    barHeight: 10,
                    showLegend: false
                )
                .opacity(balanceHidden ? 0.28 : 1)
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
            NavigationLink { BillImageImportView(api: api) } label: {
                quickTile(
                    title: "图片识账",
                    subtitle: "多图批量识别入账",
                    symbol: "doc.text.viewfinder",
                    color: palette.chartPalette[0],
                    palette: palette
                )
            }
            .buttonStyle(SpringCardButtonStyle())

            NavigationLink { PlanView(api: api) } label: {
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
                NavigationLink { BillsView(api: api) } label: {
                    HStack(spacing: 4) {
                        Text("全部").font(.caption.weight(.semibold))
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.accentSoft, in: Capsule())
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.94))
            }
            if let value = recent.value {
                if value.items.isEmpty {
                    LedgerEmptyView(title: "还没有账单", message: "已有账单会同步显示在这里。", symbol: "list.bullet.rectangle")
                } else {
                    VStack(spacing: 0) {
                        ForEach(value.items) { transaction in
                            Button { selectBill(transaction.id) } label: {
                                LedgerTransactionRow(transaction: transaction, metadata: value.metadata, hideAmount: balanceHidden)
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
            let page: LedgerPage<LedgerTransaction> = try await api.request("/transactions?limit=8&offset=0")
            let metadata = try await LedgerMetadata.load(api: api)
            return LedgerRecentData(items: page.items, metadata: metadata)
        }
    }
}
