import SwiftUI

enum RefundSourceFilterMode: Int, CaseIterable, Hashable, Identifiable {
    case all = 0
    case recent30Days = 1
    case sameAmount = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .recent30Days: return "近30天"
        case .sameAmount: return "同金额"
        }
    }
}

/// Server-authoritative page of original expenses for one refund. Only expenses can be linked:
/// the server rejects a link to an income, to another refund, or to a deleted row.
@MainActor final class LedgerRefundSourceStore: ObservableObject {
    @Published private(set) var items: [LedgerTransaction] = []
    @Published private(set) var total = 0
    @Published private(set) var loading = false
    @Published private(set) var loadingMore = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var error: String?
    private let pageSize = 30
    private var generation = 0
    private var text = ""
    private var filter: RefundSourceFilterMode = .all
    private var suggestedAmountCents: Int64?

    var hasMore: Bool { items.count < total }
    private var effectiveSearchText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if filter == .sameAmount, let cents = suggestedAmountCents, cents > 0 {
            return LedgerTransactionDraft.amountText(cents)
        }
        return ""
    }
    private var isSearching: Bool { !effectiveSearchText.isEmpty }

    /// Expenses only: a refund is income-typed, so it can never appear as its own original bill.
    private var query: LedgerBillQuery {
        var query = LedgerBillQuery()
        query.type = LedgerBillKind.expense.rawValue
        query.text = effectiveSearchText
        if filter == .recent30Days {
            let now = Date()
            let calendar = LedgerBillDates.calendar
            if let start = calendar.date(byAdding: .day, value: -30, to: now),
               let bounds = LedgerBillDates.range(start: start, end: now) {
                query.from = bounds.from
                query.to = bounds.to
            }
        }
        return query
    }

    func reload(
        api: APIClient,
        text: String,
        filter: RefundSourceFilterMode = .all,
        suggestedAmountCents: Int64? = nil
    ) async {
        generation += 1
        let ticket = generation
        self.text = text
        self.filter = filter
        self.suggestedAmountCents = suggestedAmountCents
        let query = self.query
        let searching = self.isSearching
        loading = true
        loadingMore = false
        error = nil
        defer { if generation == ticket { loading = false } }
        do {
            let page: LedgerTransactionPage = try await api.request(query.path(offset: 0, limit: pageSize))
            try page.validate(expectedOffset: 0, expectedLimit: pageSize, requiresSearch: searching)
            guard generation == ticket, !Task.isCancelled else { return }
            items = page.items
            total = page.total
            hasLoaded = true
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func next(api: APIClient) async {
        guard hasMore, !loading, !loadingMore else { return }
        let ticket = generation
        let offset = items.count
        let query = self.query
        let searching = isSearching
        loadingMore = true
        error = nil
        defer { if generation == ticket { loadingMore = false } }
        do {
            let page: LedgerTransactionPage = try await api.request(query.path(offset: offset, limit: pageSize))
            try page.validate(expectedOffset: offset, expectedLimit: pageSize, requiresSearch: searching)
            guard generation == ticket, !Task.isCancelled else { return }
            guard page.total == total, !page.items.isEmpty,
                  Set(items.map(\.id)).isDisjoint(with: Set(page.items.map(\.id))) else { throw LedgerDataError.changedPage }
            items.append(contentsOf: page.items)
        } catch {
            guard generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

@MainActor struct LedgerRefundSourcePicker: View {
    let api: APIClient
    let metadata: LedgerMetadata
    @Binding var selectedIds: [String]
    var suggestedAmountCents: Int64? = nil
    var onResolvedTransactions: (([LedgerTransaction]) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.jizhangAccountScope) private var accountScope
    @ObservedObject private var pinStore = RefundSourcePinStore.shared
    @StateObject private var store = LedgerRefundSourceStore()
    @State private var text = ""
    @State private var filter: RefundSourceFilterMode = .all
    @State private var pinnedItems: [LedgerTransaction] = []

    private var availableFilters: [SlidingFilterOption<RefundSourceFilterMode>] {
        var options: [SlidingFilterOption<RefundSourceFilterMode>] = [
            SlidingFilterOption(value: .all, title: RefundSourceFilterMode.all.title),
            SlidingFilterOption(value: .recent30Days, title: RefundSourceFilterMode.recent30Days.title)
        ]
        if let suggestedAmountCents, suggestedAmountCents > 0 {
            options.append(SlidingFilterOption(value: .sameAmount, title: "同金额 \(LedgerFormat.money(suggestedAmountCents))"))
        }
        return options
    }

    private var displayedItems: [LedgerTransaction] {
        let hasManualSearch = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !hasManualSearch, filter == .sameAmount, let target = suggestedAmountCents, target > 0 else {
            return store.items
        }
        let exact = store.items.filter { $0.amountCents == target }
        return exact.isEmpty ? store.items : exact
    }

    private var listSectionTitle: String {
        let hasManualSearch = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasManualSearch { return "搜索结果" }
        switch filter {
        case .all: return "全部支出"
        case .recent30Days: return "近 30 天支出"
        case .sameAmount:
            if let target = suggestedAmountCents, target > 0 {
                let exactCount = store.items.filter { $0.amountCents == target }.count
                return exactCount > 0 ? "同金额支出" : "含相近金额支出"
            }
            return "同金额支出"
        }
    }

    private var reloadTrigger: String {
        "\(text)|\(filter.rawValue)|\(suggestedAmountCents ?? 0)"
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("已选择 \(selectedIds.count) 笔原支出")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            if !selectedIds.isEmpty {
                                Button("清空") { selectedIds = [] }
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        SlidingFilterBar(
                            options: availableFilters,
                            selection: $filter,
                            style: .blackPill,
                            scrollable: true
                        )
                    }
                    .padding(.vertical, 2)
                }

                if !pinnedItems.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        ForEach(pinnedItems) { transaction in
                            sourceRow(transaction, palette: palette, showPinnedTag: true)
                        }
                    } header: {
                        Label("已置顶常退原单", systemImage: "pin.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.accent)
                    }
                }

                Section {
                    if store.loading && !store.hasLoaded { LedgerLoadingView(title: "正在读取支出…") }
                    if let error = store.error {
                        LedgerErrorView(message: error, showingPrevious: !store.items.isEmpty) {
                            Task { await store.reload(api: api, text: text, filter: filter, suggestedAmountCents: suggestedAmountCents) }
                        }
                    }
                    if store.hasLoaded && store.items.isEmpty && store.error == nil {
                        LedgerEmptyView(title: "没有匹配的支出",
                                        message: "只有支出可以作为退款原单；可切换筛选或直接输入金额/备注搜索。",
                                        symbol: "arrow.up.right")
                    }
                    ForEach(displayedItems) { transaction in
                        sourceRow(transaction, palette: palette, showPinnedTag: false)
                    }
                    if store.hasMore {
                        Button { Task { await store.next(api: api) } } label: {
                            HStack {
                                Spacer()
                                if store.loadingMore { ProgressView() } else { Text("加载更多") }
                                Spacer()
                            }
                        }.disabled(store.loading || store.loadingMore)
                    }
                } header: {
                    Text(listSectionTitle)
                }
            }
            .navigationTitle("选择原支出")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, prompt: "搜索备注、分类、标签或金额")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .task(id: reloadTrigger) {
                if !text.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                }
                await store.reload(api: api, text: text, filter: filter, suggestedAmountCents: suggestedAmountCents)
                onResolvedTransactions?(store.items)
            }
            .task(id: pinStore.version) {
                let ids = pinStore.pinnedIds(scope: accountScope)
                let loaded = await RefundSourceDetailLoader.load(ids: ids, api: api, pinStore: pinStore, scope: accountScope)
                pinnedItems = loaded
                if !loaded.isEmpty {
                    onResolvedTransactions?(loaded)
                }
            }
        }
    }

    private func sourceRow(_ transaction: LedgerTransaction, palette: AppThemePalette, showPinnedTag: Bool) -> some View {
        let selected = selectedIds.contains(transaction.id)
        let pinned = pinStore.isPinned(transaction.id, scope: accountScope)
        return HStack(spacing: 10) {
            Button {
                toggle(transaction)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        LedgerTransactionRow(transaction: transaction, metadata: metadata)
                        if let refund = transaction.refundSummary, refund.refundCount > 0 {
                            let remaining = max(0, transaction.amountCents - refund.totalRefundCents)
                            Text("已退 \(LedgerFormat.money(refund.totalRefundCents))（\(refund.refundCount) 笔）· 剩余 \(LedgerFormat.money(remaining))")
                                .font(.caption2)
                                .foregroundStyle(palette.accent)
                                .padding(.leading, 54)
                        }
                    }
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? palette.accent : Color.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(selected ? "已关联" : "未关联")

            Button {
                pinStore.togglePin(transaction.id, scope: accountScope)
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(pinned ? palette.accent : Color.secondary.opacity(0.75))
                    .frame(width: 34, height: 34)
                    .background(
                        (pinned ? palette.accentSoft : palette.elevatedRow),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pinned ? "取消置顶" : "置顶为常退原单")
        }
    }

    private func toggle(_ transaction: LedgerTransaction) {
        onResolvedTransactions?([transaction])
        if let index = selectedIds.firstIndex(of: transaction.id) { selectedIds.remove(at: index) }
        else { selectedIds.append(transaction.id) }
    }
}
