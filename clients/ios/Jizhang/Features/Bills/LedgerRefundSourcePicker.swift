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

/// Local presentation grouping only; never rebuild server financial totals or pagination.
enum LedgerRefundSourceRows {
    static func unique(_ items: [LedgerTransaction], excluding excluded: Set<String> = []) -> [LedgerTransaction] {
        var seen = excluded
        return items.filter {
            $0.type == .expense && !$0.isRefund && !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && seen.insert($0.id).inserted
        }
    }
}

@MainActor struct LedgerRefundSourcePicker: View {
    let api: APIClient
    let metadata: LedgerMetadata
    let selectedIds: [String]
    let onToggleSource: (LedgerTransaction) -> Void
    let onClearSelection: () -> Void
    var suggestedAmountCents: Int64? = nil
    var initialResolved: [String: LedgerTransaction] = [:]
    var onResolvedTransactions: (([LedgerTransaction]) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.jizhangAccountScope) private var accountScope
    @ObservedObject private var pinStore = RefundSourcePinStore.shared
    @StateObject private var store = LedgerRefundSourceStore()
    @State private var text = ""
    @State private var filter: RefundSourceFilterMode = .all
    @State private var resolvedById: [String: LedgerTransaction] = [:]
    @State private var locallyUnpinned: [LedgerTransaction] = []
    @State private var loadingPins = false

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

    private var hasManualSearch: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var showsPinnedSection: Bool { !hasManualSearch && filter == .all }

    private var pinnedItems: [LedgerTransaction] {
        guard showsPinnedSection else { return [] }
        return LedgerRefundSourceRows.unique(pinStore.pinnedIds(scope: accountScope).compactMap { resolvedById[$0] ?? initialResolved[$0] })
    }

    private var displayedItems: [LedgerTransaction] {
        var items = store.items
        if !hasManualSearch, filter == .sameAmount, let target = suggestedAmountCents, target > 0 {
            let exact = items.filter { $0.amountCents == target }
            if !exact.isEmpty { items = exact }
        }
        if showsPinnedSection {
            let local = locallyUnpinned.map { cached in
                store.items.first(where: { $0.id == cached.id }) ?? resolvedById[cached.id] ?? cached
            }
            items = local + items
        }
        return LedgerRefundSourceRows.unique(items, excluding: Set(pinnedItems.map(\.id)))
    }

    private var unresolvedPinnedCount: Int {
        guard showsPinnedSection else { return 0 }
        return pinStore.pinnedIds(scope: accountScope).filter { id in
            guard let transaction = resolvedById[id] ?? initialResolved[id] else { return true }
            return transaction.type != .expense || transaction.isRefund
        }.count
    }

    private var listSectionTitle: String {
        if hasManualSearch { return "搜索结果" }
        switch filter {
        case .all: return pinnedItems.isEmpty ? "全部支出" : "其他支出"
        case .recent30Days: return "近 30 天支出"
        case .sameAmount:
            if let target = suggestedAmountCents, store.items.contains(where: { $0.amountCents == target }) {
                return "同金额支出"
            }
            return "含相近金额支出"
        }
    }

    private var reloadTrigger: String { "\(text)|\(filter.rawValue)|\(suggestedAmountCents ?? 0)" }
    private var pinHydrationKey: String { "\(accountScope)|\(pinStore.version)" }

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
                                Button(action: onClearSelection) {
                                    Text("清空").font(.footnote.weight(.semibold))
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        SlidingFilterBar(options: availableFilters, selection: $filter, style: .blackPill, scrollable: true)
                    }
                    .jizhangThemedRow()
                }

                if showsPinnedSection && (loadingPins || !pinnedItems.isEmpty || unresolvedPinnedCount > 0) {
                    Section {
                        if loadingPins && pinnedItems.isEmpty {
                            HStack(spacing: 8) { ProgressView(); Text("正在读取置顶原单…").foregroundStyle(.secondary) }
                                .jizhangThemedRow()
                        }
                        if !loadingPins && unresolvedPinnedCount > 0 {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("部分置顶原单暂时无法读取；置顶记录仍已保留。")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Button("重试读取置顶原单") { Task { await hydrateMissingPins() } }
                                    .buttonStyle(.jizhangSecondaryCompact)
                            }
                            .jizhangThemedRow()
                        }
                        ForEach(pinnedItems) { sourceRow($0, palette: palette).jizhangThemedRow() }
                    } header: {
                        Label("已置顶常退原单", systemImage: "pin.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.readableTint(palette.accent, on: palette.canvas, minimumContrast: 4.5))
                    }
                }

                Section {
                    if store.loading && !store.hasLoaded {
                        LedgerLoadingView(title: "正在读取支出…").jizhangThemedRow()
                    }
                    if let error = store.error {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(palette.readableTint(palette.destructiveText, on: palette.cardSurface, minimumContrast: 4.5))
                            Button("重新读取") {
                                Task { await reload() }
                            }
                            .buttonStyle(.jizhangSecondaryCompact)
                        }
                        .jizhangThemedRow()
                    }
                    if store.hasLoaded && !store.loading && displayedItems.isEmpty && store.error == nil {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(pinnedItems.isEmpty
                                  ? (hasManualSearch || filter != .all ? "没有匹配的支出" : "还没有可关联的原支出")
                                  : "其他支出已全部显示在置顶区", systemImage: "magnifyingglass")
                                .font(.subheadline.weight(.semibold))
                            Text(pinnedItems.isEmpty
                                 ? (hasManualSearch || filter != .all
                                    ? "只有原支出可关联退款。试试清空搜索、切回全部，或输入金额、备注查找历史原单。"
                                    : "先记录一笔支出，再返回关联退款。收入、退款和已删除的账单不能作为原单。")
                                 : "置顶原单不会在下方重复出现；可继续加载更多历史支出。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if hasManualSearch || filter != .all {
                                Button("查看全部支出") { text = ""; filter = .all }
                                    .buttonStyle(.jizhangSecondaryCompact)
                            }
                        }
                        .padding(.vertical, 8)
                        .jizhangThemedRow()
                    }
                    ForEach(displayedItems) { sourceRow($0, palette: palette).jizhangThemedRow() }
                    if store.hasMore {
                        Button {
                            Task {
                                await store.next(api: api)
                                remember(store.items)
                            }
                        } label: {
                            HStack {
                                Spacer()
                                if store.loadingMore { ProgressView() } else { Text("加载更多") }
                                Spacer()
                            }
                            .frame(minHeight: 44)
                        }
                        .disabled(store.loading || store.loadingMore)
                        .jizhangThemedRow()
                    }
                } header: { Text(listSectionTitle) }
            }
            .jizhangThemedList()
            .navigationTitle("选择原支出")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, prompt: "搜索备注、分类、标签或金额")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task(id: reloadTrigger) {
                if !text.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                }
                await reload()
            }
            .task(id: pinHydrationKey) { await hydrateMissingPins() }
        }
        .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Custom adaptive content: the full-width title sits above metadata and amount instead of
    /// squeezing the shared wide row alongside two trailing icons on a 375pt phone.
    private func sourceRow(_ transaction: LedgerTransaction, palette: AppThemePalette) -> some View {
        let selected = selectedIds.contains(transaction.id)
        let pinned = pinStore.isPinned(transaction.id, scope: accountScope)
        let title = transaction.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let accent = palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5)
        let amountTint = palette.readableTint(palette.expenseTint, on: palette.cardSurface, minimumContrast: 4.5)
        return HStack(alignment: .top, spacing: 4) {
            Button {
                remember([transaction])
                onToggleSource(transaction)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? accent : Color.secondary)
                        .frame(width: 24, height: 44)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title.isEmpty ? metadata.categoryName(transaction.categoryId) : title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(metadata.categoryName(transaction.categoryId)) · \(metadata.accountName(transaction.accountId)) · \(LedgerFormat.date(transaction.date, time: true))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Text(LedgerFormat.wrappingMoney(transaction.amountCents))
                            .accessibilityLabel(LedgerFormat.money(transaction.amountCents))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(amountTint)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        if let refund = transaction.refundSummary, refund.refundCount > 0 {
                            let remaining = max(0, transaction.amountCents - refund.totalRefundCents)
                            Text("已退 \(LedgerFormat.wrappingMoney(refund.totalRefundCents))（\(refund.refundCount) 笔）· 剩余 \(LedgerFormat.wrappingMoney(remaining))")
                                .accessibilityLabel("已退 \(LedgerFormat.money(refund.totalRefundCents))（\(refund.refundCount) 笔），剩余 \(LedgerFormat.money(remaining))")
                                .font(.caption2)
                                .foregroundStyle(accent)
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(selected ? "已关联" : "未关联")
            .accessibilityAddTraits(selected ? [.isSelected] : [])

            Button { togglePin(transaction) } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(pinned ? palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5) : Color.secondary)
                    .frame(width: 44, height: 44)
                    .background(pinned ? palette.accentSoft : palette.elevatedRow, in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pinned ? "取消置顶" : "置顶为常退原单")
        }
    }

    private func reload() async {
        await store.reload(api: api, text: text, filter: filter, suggestedAmountCents: suggestedAmountCents)
        guard !Task.isCancelled else { return }
        remember(store.items)
    }

    private func remember(_ items: [LedgerTransaction]) {
        for item in items where item.type == .expense && !item.isRefund {
            if resolvedById[item.id]?.refundDetails == nil || item.refundDetails != nil {
                resolvedById[item.id] = item
            }
        }
        onResolvedTransactions?(items)
    }

    private func togglePin(_ transaction: LedgerTransaction) {
        remember([transaction])
        let oldPinned = pinStore.pinnedIds(scope: accountScope)
        pinStore.togglePin(transaction.id, scope: accountScope)
        let livePinned = Set(pinStore.pinnedIds(scope: accountScope))
        // Also keep a cap-evicted pin visible locally, even if it is outside this API page.
        let removed = oldPinned.filter { !livePinned.contains($0) }.compactMap { resolvedById[$0] }
        locallyUnpinned = LedgerRefundSourceRows.unique(removed + locallyUnpinned, excluding: livePinned)
        // cached row + observed pin version regroup immediately, without reloading list API.
    }

    private func hydrateMissingPins() async {
        remember(initialResolved.values.filter { resolvedById[$0.id] == nil })
        let missing = pinStore.pinnedIds(scope: accountScope).filter { id in
            guard let transaction = resolvedById[id] else { return true }
            return transaction.type != .expense || transaction.isRefund
        }
        guard !missing.isEmpty else { return }
        loadingPins = true
        defer { loadingPins = false }
        let loaded = await RefundSourceDetailLoader.load(ids: missing, api: api, pinStore: pinStore, scope: accountScope)
        guard !Task.isCancelled else { return }
        remember(loaded)
    }
}
