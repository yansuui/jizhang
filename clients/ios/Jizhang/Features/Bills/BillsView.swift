import SwiftUI

@MainActor final class LedgerBillsStore: ObservableObject {
    @Published private(set) var items: [LedgerTransaction] = []
    @Published private(set) var metadata = LedgerMetadata.empty
    @Published private(set) var total = 0
    @Published private(set) var loading = false
    @Published private(set) var loadingMore = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var error: String?
    /// 服务端权威的按天合计；为空表示"不可用"，绝不退化成客户端累加。
    @Published private(set) var summaries: [String: LedgerDaySummary] = [:]
    @Published private(set) var summaryError: String?
    /// 当前查询是否具备请求每日合计的条件（整月且不超过 32 天）。
    @Published private(set) var summaryRequested = false
    private var generation = 0
    private var owner: UUID?
    private var loadedQuery: LedgerBillQuery?
    private var revision: String?
    private let pageSize = 50

    func prepare(query: LedgerBillQuery) {
        guard loadedQuery != query else { return }
        generation += 1
        loadedQuery = query
        items = []
        total = 0
        hasLoaded = false
        error = nil
        loading = true
        loadingMore = false
        summaries = [:]
        summaryError = nil
        summaryRequested = LedgerBillDates.summaryScope(query) != nil
    }

    func reload(api: APIClient, query: LedgerBillQuery) async {
        generation += 1
        let ticket = generation
        if loadedQuery != query || owner != api.identity { items = []; total = 0; hasLoaded = false }
        owner = api.identity
        loadedQuery = query
        loading = true
        loadingMore = false
        error = nil
        summaries = [:]
        summaryError = nil
        let scope = LedgerBillDates.summaryScope(query)
        summaryRequested = scope != nil
        defer { if generation == ticket { loading = false } }
        do {
            let searching = !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let page: LedgerTransactionPage = try await api.request(query.path(limit: pageSize))
            try page.validate(expectedOffset: 0, expectedLimit: pageSize, requiresSearch: searching)
            let metadata = try await LedgerMetadata.load(api: api)
            guard generation == ticket, !Task.isCancelled else { return }
            self.metadata = metadata
            items = page.items
            total = page.total
            revision = page.searchRevision
            hasLoaded = true
            guard let scope else { return }
            await loadSummaries(api: api, query: query, scope: scope, searching: searching,
                                expectedRevision: page.searchRevision, ticket: ticket)
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func next(api: APIClient) async {
        guard owner == api.identity, let query = loadedQuery, !loading, !loadingMore, items.count < total else { return }
        let ticket = generation
        let offset = items.count
        loadingMore = true
        error = nil
        defer { if generation == ticket { loadingMore = false } }
        do {
            let page: LedgerTransactionPage = try await api.request(query.path(offset: offset, limit: pageSize))
            try page.validate(expectedOffset: offset, expectedLimit: pageSize, requiresSearch: !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            guard generation == ticket, !Task.isCancelled else { return }
            guard page.total == total, page.searchRevision == revision,
                  !page.items.isEmpty,
                  Set(items.map(\.id)).isDisjoint(with: Set(page.items.map(\.id))) else {
                throw LedgerDataError.changedPage
            }
            items.append(contentsOf: page.items)
            recheckSummaryCounts()
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    /// 每日合计只来自服务端；任何解码/校验失败都清空展示并给出原因。
    private func loadSummaries(api: APIClient, query: LedgerBillQuery,
                               scope: (from: Int64, to: Int64), searching: Bool,
                               expectedRevision: String?, ticket: Int) async {
        do {
            let page: LedgerDaySummaryPage = try await api.request(LedgerDaySummaryRequest.path(for: query, scope: scope))
            let decoded = try page.validate(searching: searching, expectedSearchRevision: expectedRevision, scope: scope)
            try LedgerDaySummaryPage.validateCounts(rows: items, total: total, summaries: decoded)
            guard generation == ticket, !Task.isCancelled else { return }
            summaries = decoded
            summaryError = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            summaries = [:]
            summaryError = error.localizedDescription
        }
    }

    /// 分页补齐后重新核对"每日笔数"与服务端一致；完全加载时才要求逐日相等。
    private func recheckSummaryCounts() {
        guard !summaries.isEmpty else { return }
        do {
            try LedgerDaySummaryPage.validateCounts(rows: items, total: total, summaries: summaries)
        } catch {
            summaries = [:]
            summaryError = error.localizedDescription
        }
    }
}

struct LedgerTransactionPage: Decodable {
    let items: [LedgerTransaction]
    let total: Int
    let limit: Int
    let offset: Int
    let searchVersion: Int?
    let searchRevision: String?

    func validate(expectedOffset: Int, expectedLimit: Int, requiresSearch: Bool = false) throws {
        if requiresSearch {
            guard searchVersion == 1, let searchRevision, !searchRevision.isEmpty else { throw LedgerDataError.unsupportedSearch }
        }
        guard offset == expectedOffset, limit == expectedLimit, total >= 0,
              offset >= 0, offset <= total, items.count <= limit, items.count <= total - offset,
              Set(items.map(\.id)).count == items.count else { throw LedgerDataError.invalidResponse }
    }
}

@MainActor struct BillsView: View {
    @ObservedObject var api: APIClient
    @State private var query: LedgerBillQuery
    @StateObject private var store: LedgerBillsStore
    @State private var selectedBill: LedgerBillSelection?
    @State private var activeSheet: BillsSheet?
    private let onRecord: (() -> Void)?

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.jizhangAccountScope) private var accountScope
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var pinStore = RefundSourcePinStore.shared

    private enum BillsSheet: Identifiable {
        case dates
        case billOCR
        case refund(LedgerTransaction)

        var id: String {
            switch self {
            case .dates: return "dates"
            case .billOCR: return "billOCR"
            case .refund(let tx): return "refund:" + tx.id
            }
        }
    }

    /// 默认进入「本月」；显式传入查询（账户/分类/标签入口）保留其自己的日期范围。
    init(
        api: APIClient,
        initialQuery: LedgerBillQuery = LedgerBillDates.monthQuery(containing: Date()),
        store: LedgerBillsStore? = nil,
        onRecord: (() -> Void)? = nil
    ) {
        self.api = api
        self.onRecord = onRecord
        _query = State(initialValue: initialQuery)
        _store = StateObject(wrappedValue: store ?? LedgerBillsStore())
    }

    private var grouped: [(String, [LedgerTransaction])] {
        let groups = Dictionary(grouping: store.items) { LedgerFormat.dayKey($0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        billScroll
        .navigationTitle("账单")
        .toolbar {
            if let onRecord {
                ToolbarItem(placement: .topBarLeading) {
                    billOCRToolbarButton
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onRecord) {
                        Label("记一笔", systemImage: "plus.circle.fill")
                    }
                    .accessibilityLabel("记一笔收入或支出")
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    billOCRToolbarButton
                }
            }
        }
        .searchable(text: $query.text, prompt: "搜索备注、分类或标签")
        .ledgerBillDetail(api: api, selection: $selectedBill, metadata: store.metadata)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .dates:
                LedgerBillDateFilter(query: $query)
            case .billOCR:
                NavigationStack {
                    BillImageImportView(api: api, isModal: true)
                }
            case .refund(let original):
                LedgerTransactionEditor(api: api, refundOf: original) {
                    activeSheet = nil
                }
            }
        }
        .task(id: LedgerBillsReadKey(query: query, revision: api.ledgerRevision)) {
            store.prepare(query: query)
            if !query.text.isEmpty {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            await store.reload(api: api, query: query)
        }
        .refreshable { await store.reload(api: api, query: query) }
    }

    private var billOCRToolbarButton: some View {
        Button { activeSheet = .billOCR } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text.viewfinder")
                Text("识图")
            }
            .font(.subheadline.weight(.medium))
        }
        .accessibilityLabel("图片识账")
    }

    private var billScroll: some View {
        let palette = preset.palette(for: colorScheme)
        return ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 16)

                LazyVStack(alignment: .leading, spacing: 12) {
                    filterControls(palette: palette)

                    if let bills = api.offlineBills {
                        LedgerOfflineLink(api: api, bills: bills)
                    }

                    if store.loading && !store.hasLoaded {
                        LedgerCard { LedgerLoadingView(title: "正在读取账单…") }
                    }
                    if let error = store.error {
                        LedgerErrorView(message: error, showingPrevious: !store.items.isEmpty) {
                            Task { await store.reload(api: api, query: query) }
                        }
                    }
                    if store.hasLoaded && store.items.isEmpty && !store.loading {
                        LedgerCard {
                            LedgerEmptyView(title: "没有找到相关账单", message: "可以更换关键词或筛选条件。", symbol: "doc.text.magnifyingglass")
                        }
                    }

                    // Lazy groups are recycled while scrolling; entrance state would restart and
                    // briefly hide an already-read day. Keep stable day identities and no entrance.
                    ForEach(grouped, id: \.0) { group in
                        let day = group.0
                        let transactions = group.1
                        dayCard(day: day, transactions: transactions, palette: palette)
                    }

                    if store.hasLoaded && !store.items.isEmpty {
                        VStack(spacing: 10) {
                            if store.items.count < store.total {
                                Button {
                                    Task { await store.next(api: api) }
                                } label: {
                                    HStack(spacing: 8) {
                                        if store.loadingMore {
                                            ProgressView().controlSize(.small)
                                        }
                                        Text(store.loadingMore ? "加载中…" : "加载更多账单")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(palette.cardSurface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.cardBorder, lineWidth: 0.75))
                                }
                                .buttonStyle(SpringCardButtonStyle(scale: 0.97))
                                .disabled(store.loading || store.loadingMore)
                            }
                            Text("已显示 \(store.items.count) / \(store.total) 笔")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
    }

    private func dayCard(day: String, transactions: [LedgerTransaction], palette: AppThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            LedgerDaySummaryHeader(day: day, summary: store.summaries[day],
                                   summaryAvailable: store.summaryRequested)
            Divider().padding(.horizontal, 16).opacity(0.55)
            VStack(spacing: 0) {
                ForEach(transactions) { transaction in
                    Button { selectBill(transaction.id) } label: {
                        LedgerTransactionRow(transaction: transaction, metadata: store.metadata)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(SpringCardButtonStyle(scale: 0.985))
                    .contextMenu {
                        Button {
                            selectBill(transaction.id)
                        } label: {
                            Label("查看详情", systemImage: "doc.text")
                        }
                        if transaction.type == .expense && !transaction.isRefund {
                            let pinned = pinStore.isPinned(transaction.id, scope: accountScope)
                            Button {
                                activeSheet = .refund(transaction)
                            } label: {
                                Label("记录退款", systemImage: "arrow.uturn.backward")
                            }
                            Button {
                                pinStore.togglePin(transaction.id, scope: accountScope)
                            } label: {
                                Label(
                                    pinned ? "取消置顶常退原单" : "置顶为常退原单",
                                    systemImage: pinned ? "pin.slash" : "pin"
                                )
                            }
                        }
                    }
                    if transaction.id != transactions.last?.id {
                        Divider().padding(.leading, 70).padding(.trailing, 16).opacity(0.55)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.22 : 0.04), radius: 14, y: 6)
    }

    private func filterControls(palette: AppThemePalette) -> some View {
        let typeBinding = Binding<Int>(
            get: { query.type ?? -1 },
            set: { query.type = $0 == -1 ? nil : $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            SlidingFilterBar(
                options: [
                    SlidingFilterOption(value: -1, title: "全部"),
                    SlidingFilterOption(value: 0, title: "支出"),
                    SlidingFilterOption(value: 1, title: "收入")
                ],
                selection: typeBinding,
                style: .blackPill,
                scrollable: false
            )
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    accountFilter(palette: palette).fixedSize(horizontal: true, vertical: false)
                    dateFilter(palette: palette).fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    accountFilter(palette: palette)
                    dateFilter(palette: palette)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if query.categoryId != nil || query.tag != nil {
                HStack(spacing: 8) {
                    if let id = query.categoryId {
                        StatusBadgePill(title: "分类：" + store.metadata.categoryName(id), color: palette.accent)
                    }
                    if let tag = query.tag {
                        StatusBadgePill(title: "#" + tag, color: palette.chartPalette[2])
                    }
                    Spacer()
                    Button {
                        withAnimation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion)) {
                            query.categoryId = nil
                            query.tag = nil
                        }
                    } label: {
                        Text("清除")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除分类和标签筛选")
                    .accessibilityIdentifier("bill-filter-clear")
                }
            }
            ledgerLinks(palette: palette)
            dailySummaryStatus
        }
        .padding(12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.24 : 0.05), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bill-filters")
    }

    private func ledgerLinks(palette: AppThemePalette) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 16))
        return VStack(alignment: .leading, spacing: 2) {
            Text("普通账单含退款，不含独立工资和转账。")
                .font(.caption).foregroundStyle(.secondary)
            layout {
                NavigationLink {
                    LedgerEntriesView(api: api, bills: query).id(api.identity)
                } label: {
                    Label("统一流水", systemImage: "list.bullet.rectangle")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("bills.entries")
                .accessibilityHint("沿用当前账户和日期，查看全部来源")
                NavigationLink { LedgerSalariesView(api: api) } label: {
                    Label("工资明细", systemImage: "banknote")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("bills.salaries")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
            .buttonStyle(.plain)
            if query.categoryId != nil || query.tag != nil || !query.text.isEmpty || query.type != nil {
                Text("统一流水仅沿用账户和日期。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// 每日合计的可用性说明：范围不满足整月/32 天时明确提示，读取失败时给出原因。
    @ViewBuilder private var dailySummaryStatus: some View {
        if !store.summaryRequested {
            Text(LedgerBillDates.dailySummaryHint)
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("每日合计不可用：" + LedgerBillDates.dailySummaryHint)
        } else if let error = store.summaryError {
            Text("每日合计暂不可用：" + error)
                .font(.caption).foregroundStyle(preset.palette(for: colorScheme).warningTint)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("每日合计暂不可用")
        }
    }

    private func accountFilter(palette: AppThemePalette) -> some View {
        Menu {
            Button("全部账户") { query.accountId = nil }
            ForEach(store.metadata.accounts) { account in
                Button(account.name) { query.accountId = account.id }
            }
        } label: {
            filterLabel(query.accountId.map { store.metadata.accountName($0) } ?? "全部账户", symbol: "creditcard", palette: palette)
        }
        .accessibilityLabel("切换账户")
        .accessibilityValue(query.accountId.map { store.metadata.accountName($0) } ?? "全部账户")
    }

    private func dateFilter(palette: AppThemePalette) -> some View {
        Menu {
            Button("全部日期") { query.from = nil; query.to = nil }
            Button("本月") { selectMonth(Date()) }
            Button("上月") {
                if let date = LedgerBillDates.calendar.date(byAdding: .month, value: -1, to: Date()) { selectMonth(date) }
            }
            Button("选择月份或日期范围…") { activeSheet = .dates }
        } label: {
            filterLabel(LedgerBillDates.title(query: query), symbol: "calendar", palette: palette)
        }
        .accessibilityLabel("筛选日期")
        .accessibilityValue(LedgerBillDates.title(query: query))
    }

    private func filterLabel(_ title: String, symbol: String, palette: AppThemePalette) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(palette.elevatedRow, in: Capsule())
        .contentShape(Capsule())
    }

    private func selectMonth(_ date: Date) {
        let bounds = LedgerBillDates.month(containing: date)
        query.from = bounds.from
        query.to = bounds.to
    }

    private func selectBill(_ id: String) {
        withAnimation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion)) {
            selectedBill = LedgerBillSelection(id: id)
        }
    }
}

private struct LedgerBillsReadKey: Hashable { let query: LedgerBillQuery; let revision: Int }
struct LedgerBillSelection: Identifiable { let id: String }

/// 按天分组的分区头：日期 + 服务端权威的「支出 / 收入 / 笔数」。
///
/// `summary` 为空时：当前筛选无法被服务端汇总（全部日期 / 自定义区间 / 超过 32 天）就只显示
/// 日期，由顶部提示说明原因；可以汇总但还没读到时显示占位符。任何情况下都不做本地行求和。
struct LedgerDaySummaryHeader: View {
    let day: String
    let summary: LedgerDaySummary?
    /// 当前查询是否具备请求每日合计的条件。为 `false` 时连占位符也不显示。
    var summaryAvailable = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(LedgerFormat.date(dayStart, time: false))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if summaryAvailable {
                    Text(summary.map { "\($0.count) 笔" } ?? "— 笔")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(palette.elevatedRow, in: Capsule())
                }
            }
            if summaryAvailable {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 10) { metrics(intrinsicWidth: false, palette: palette) }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 12) { metrics(intrinsicWidth: true, palette: palette) }
                        VStack(alignment: .leading, spacing: 10) { metrics(intrinsicWidth: false, palette: palette) }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier("bill-day-summary")
    }

    @ViewBuilder private func metrics(intrinsicWidth: Bool, palette: AppThemePalette) -> some View {
        LedgerDaySummaryMetric(title: "支出", amount: summary.map { LedgerFormat.money($0.expenseCents) },
                               symbol: "arrow.up.right", tint: palette.expenseTint, intrinsicWidth: intrinsicWidth)
        LedgerDaySummaryMetric(title: "收入", amount: summary.map { LedgerFormat.money($0.incomeCents) },
                               symbol: "arrow.down.left", tint: palette.incomeTint, intrinsicWidth: intrinsicWidth)
    }

    private var dayStart: Int64 {
        LedgerDaySummaryPage.dayStart(day).map { $0 + 12 * 3_600_000 } ?? 0
    }

    private var accessibilityText: String {
        guard summaryAvailable else { return LedgerFormat.date(dayStart) }
        guard let summary else { return LedgerFormat.date(dayStart) + "，每日合计暂不可用" }
        return LedgerFormat.date(dayStart) + "，支出 " + LedgerFormat.money(summary.expenseCents)
            + "，收入 " + LedgerFormat.money(summary.incomeCents) + "，共 \(summary.count) 笔"
    }
}

/// Natural widths decide whether the two totals fit side by side. In the vertical fallback,
/// allow the complete integer-cent amount to wrap, even at maximum Dynamic Type, never to 6pt.
struct LedgerDaySummaryMetric: View {
    let title: String
    let amount: String?
    let symbol: String
    let tint: Color
    let intrinsicWidth: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.caption2.weight(.medium)).foregroundStyle(tint)
            Text(amount ?? "—")
                .font(.system(.subheadline, design: .rounded).weight(.bold)).monospacedDigit()
                .lineLimit(intrinsicWidth ? 1 : nil).minimumScaleFactor(0.75)
                .layoutPriority(1)
                .foregroundStyle(.primary)
                .privacySensitive()
        }
        .fixedSize(horizontal: intrinsicWidth, vertical: true)
        .frame(maxWidth: intrinsicWidth ? nil : .infinity, alignment: .leading)
    }
}

/// 系统 sheet 内的账单详情（物品详情等既有入口复用同一张卡片）。
@MainActor struct LedgerBillDetailSheet: View {
    let api: APIClient
    let transactionID: String
    let metadata: LedgerMetadata
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let palette = preset.palette(for: colorScheme)
        LedgerBillDetailCard(api: api, transactionID: transactionID, metadata: metadata,
                             onClose: { dismiss() })
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The system sheet owns its dimming and pull-to-dismiss; no second black mask.
            .background(palette.canvas)
            .presentationBackground(palette.canvas)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
    }
}

/// 编辑表单冲突核对与其它只读场景复用的账单摘要（保持既有排版）。
struct LedgerBillDetailContent: View {
    let transaction: LedgerTransaction
    let metadata: LedgerMetadata
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(spacing: 20) {
            LedgerCard {
                VStack(spacing: 12) {
                    LedgerSymbol(name: LedgerCategoryVisuals.symbol(for: transaction, metadata: metadata),
                                 color: LedgerCategoryVisuals.color(for: transaction, metadata: metadata, palette: palette))
                    Text(transaction.kindTitle).font(.subheadline).foregroundStyle(.secondary)
                    Text(transaction.sign + LedgerFormat.money(transaction.amountCents))
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold)).monospacedDigit()
                        .foregroundStyle(transaction.type == .income ? palette.incomeTint : palette.expenseTint)
                        .minimumScaleFactor(0.75).lineLimit(1).layoutPriority(1)
                }.frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            LedgerCard {
                LedgerFieldRow(title: "分类", value: metadata.categoryName(transaction.categoryId))
                Divider()
                LedgerFieldRow(title: "账户", value: metadata.accountName(transaction.accountId))
                Divider()
                LedgerFieldRow(title: "日期", value: LedgerFormat.date(transaction.date, time: true))
                Divider()
                LedgerFieldRow(title: "资金用途", value: transaction.fundPurpose?.title ?? "尚未归类")
                if !transaction.note.isEmpty {
                    Divider()
                    LedgerFieldRow(title: "备注", value: transaction.note)
                }
                if !transaction.tags.isEmpty {
                    Divider()
                    LedgerFieldRow(title: "标签", value: transaction.tags.joined(separator: " · "))
                }
                if let refund = transaction.refundSummary, refund.refundCount > 0 {
                    Divider()
                    LedgerFieldRow(title: "关联退款", value: refund.receiptText)
                    LedgerFieldRow(title: "本单退款", value: refund.originalText(wrapping: true))
                    Text("普通收支中，退款单独计入收入，原支出金额保持不变。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}
