import SwiftUI

@MainActor struct LedgerEntriesView: View {
    @ObservedObject var api: APIClient
    @State private var query: LedgerEntriesQuery
    private let originalQuery: LedgerEntriesQuery
    private let expectedCents: Int64?
    private let expectedCount: Int?
    @StateObject private var store = LedgerEntriesStore()
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @EnvironmentObject private var transfers: LedgerTransferMutation
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var scheme
    @State private var choosingDates = false
    @State private var selectedBill: LedgerBillSelection?
    @State private var readOnlyBill: LedgerBillSelection?

    init(api: APIClient, bills: LedgerBillQuery) {
        self.init(api: api, query: LedgerEntriesQuery(bills: bills))
    }

    init(api: APIClient, query: LedgerEntriesQuery, expectedCents: Int64? = nil, expectedCount: Int? = nil) {
        self.api = api
        self.originalQuery = query
        self.expectedCents = expectedCents
        self.expectedCount = expectedCount
        _query = State(initialValue: query)
    }

    private var palette: AppThemePalette { preset.palette(for: scheme) }
    private var key: LedgerEntriesStore.ReadKey {
        .init(identity: api.identity, revision: api.ledgerRevision, query: query)
    }

    var body: some View {
        List {
            filters
            if let error = store.error {
                LedgerErrorView(message: error, showingPrevious: store.first != nil) {
                    Task { await store.reload(api: api, query: query) }
                }
                .listRowBackground(Color.clear)
            }
            if let page = store.first {
                totals(page)
                if store.items.isEmpty {
                    LedgerEmptyView(title: "没有符合条件的流水", message: "可以更换类型、账户或日期。")
                        .jizhangThemedRow()
                } else {
                    Section {
                        ForEach(store.items) { entry in
                            entryLink(entry).jizhangThemedRow()
                        }
                        if store.hasMore && store.error == nil {
                            Button {
                                Task { await store.next(api: api, query: query) }
                            } label: {
                                Text(store.loading ? "加载中…" : "加载更多流水")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .disabled(store.loading)
                            .jizhangThemedRow()
                        }
                    } footer: {
                        Text("已显示 \(store.items.count) / \(page.total) 笔")
                    }
                }
            } else if store.loading {
                LedgerLoadingView(title: "正在读取流水…").jizhangThemedRow()
            }
        }
        .jizhangThemedList()
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .navigationTitle("统一流水")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { privacy.toggleBalanceHidden() } label: {
                    Image(systemName: privacy.isBalanceHidden ? "eye.slash.fill" : "eye.fill")
                }
                .accessibilityLabel(privacy.isBalanceHidden ? "显示金额" : "隐藏金额")
                .accessibilityHint("与首页同步")
            }
        }
        .ledgerBillDetail(api: api, selection: $selectedBill, metadata: store.metadata)
        .sheet(item: $readOnlyBill) { selected in
            LedgerReadOnlyBill(api: api, id: selected.id).id(api.identity)
        }
        .sheet(isPresented: $choosingDates) { LedgerBillDateFilter(query: $query.scope) }
        .task(id: key) { await store.reload(api: api, query: query, force: false) }
        .refreshable { await store.reload(api: api, query: query) }
    }

    private var filters: some View {
        Section {
            Picker("类型", selection: $query.filter) {
                ForEach(LedgerEntriesQuery.Filter.allCases, id: \.self) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.menu)
            .jizhangThemedRow()
            Menu {
                Button("全部账户") { query.scope.accountId = nil }
                ForEach(store.metadata.accounts) { account in
                    Button(account.name) { query.scope.accountId = account.id }
                }
            } label: {
                LabeledContent("账户", value: query.scope.accountId.map { store.metadata.accountName($0) } ?? "全部账户")
                    .frame(minHeight: 36)
            }
            .jizhangThemedRow()
            Button { choosingDates = true } label: {
                LabeledContent("日期", value: LedgerBillDates.title(query: query.scope))
                    .frame(minHeight: 36)
            }
            .jizhangThemedRow()
        } footer: {
            Text(filterExplanation)
        }
    }

    private var filterExplanation: String {
        switch query.filter {
        case .standaloneIncome, .categorizedIncome, .salary, .income:
            return "总收入包含独立登记的收入和收入账单。分类合计只统计收入账单，含工资分类和到账退款。工资明细同时包含两种来源。"
        case .fixedExpense:
            return "仅列出已关联的有效支出，按实际扣款日期核对。每笔已包含在原始支出中。"
        case .refund, .netConsumption:
            return "净消费为原始支出减到账退款。退款按到账日期和收款账户计一次，跨月退款不改写原支出。"
        case .incomeExcludingRefunds, .ordinary:
            return "不含退款收入包括普通收入和工资。普通收入不含工资及退款。"
        default:
            return "全部收支包括收入和支出。转账按转出或转入账户筛选，只在全部流水和转账中列出。"
        }
    }

    private func totals(_ page: LedgerEntriesPage) -> some View {
        let summary = page.summary
        return Section("筛选合计 · \(page.total) 笔") {
            if !privacy.isBalanceHidden,
               let notice = page.changeNotice(query: query, original: originalQuery,
                                              expectedCents: expectedCents, expectedCount: expectedCount) {
                Label(notice, systemImage: "arrow.clockwise")
                    .font(.footnote).jizhangThemedRow()
            }
            if query.filter == .netConsumption, let net = summary.netConsumptionCents {
                total("原始支出", cents: summary.expenseCents, color: palette.expenseTint)
                total("到账退款", cents: summary.refundIncomeCents, color: palette.incomeTint)
                total("净消费", cents: net)
            } else if query.filter != .transfer {
                total("收入", cents: summary.incomeCents, color: palette.incomeTint)
                total("支出", cents: summary.expenseCents, color: palette.expenseTint)
                total("结余", cents: summary.surplusCents)
            }
            if query.filter == .all || query.filter == .transfer {
                total("转账", cents: summary.transferCents)
            }
        }
    }

    private func total(_ title: String, cents: Int64, color: Color = .primary) -> some View {
        LabeledContent {
            Text(privacy.isBalanceHidden ? "••••" : LedgerFormat.wrappingMoney(cents))
                .foregroundStyle(privacy.isBalanceHidden ? Color.secondary : color)
                .accessibilityLabel(privacy.isBalanceHidden ? "金额已隐藏" : LedgerFormat.money(cents))
                .monospacedDigit().privacySensitive()
        } label: { Text(title) }
        .jizhangThemedRow()
    }

    @ViewBuilder private func entryLink(_ entry: LedgerEntry) -> some View {
        let label = LedgerEntryRow(entry: entry, metadata: store.metadata, hidden: privacy.isBalanceHidden)
        switch entry.destination {
        case .bill:
            Button {
                let selection = LedgerBillSelection(id: entry.id.record)
                if query.filter == .fixedExpense { readOnlyBill = selection } else { selectedBill = selection }
            } label: { label }
                .buttonStyle(.plain)
        case .salary:
            NavigationLink {
                LedgerSalaryDetailView(api: api, salaryID: entry.id.record, metadata: store.metadata)
            } label: { label }
        case .transfer(let transfer):
            NavigationLink {
                LedgerTransferDetailView(api: api, initial: transfer, metadata: store.metadata, mutation: transfers)
            } label: { label }
        }
    }
}

private struct LedgerEntryRow: View {
    let entry: LedgerEntry
    let metadata: LedgerMetadata
    let hidden: Bool
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var textSize

    private var details: (icon: String, title: String, account: String) {
        switch entry.destination {
        case .bill(let id, let account):
            let category = metadata.categories.first { $0.id == id }
            let icon = LedgerCategoryVisuals.symbol(icon: category?.icon, type: entry.direction ?? .expense,
                                                    categoryName: category?.name, isRefund: entry.kind == .refund)
            let title = entry.kind == .salary ? "工资 · 收入账单"
                : entry.kind == .refund ? "退款" : entry.kind.title + " · " + metadata.categoryName(id)
            return (icon, title, metadata.accountName(account))
        case .salary(let account):
            return ("banknote.fill", "工资 · 独立登记", metadata.accountName(account))
        case .transfer(let item):
            let route = metadata.accountName(item.fromAccountId) + " → " + metadata.accountName(item.toAccountId)
            return ("arrow.left.arrow.right", "转账", route)
        }
    }

    var body: some View {
        let palette = preset.palette(for: scheme)
        let tint = entry.direction.map { $0 == .expense ? palette.expenseTint : palette.incomeTint }
        let info = details
        let sign = entry.direction.map { $0 == .expense ? "−" : "+" } ?? ""
        let layout = textSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return HStack(alignment: .top, spacing: 10) {
            LedgerSymbol(name: info.icon, color: tint)
            VStack(alignment: .leading, spacing: 4) {
                layout {
                    Text(info.title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                    Text(hidden ? "••••" : sign + LedgerFormat.wrappingMoney(entry.amountCents))
                        .monospacedDigit().font(.subheadline.weight(.semibold))
                        .foregroundStyle(hidden ? Color.secondary : (tint ?? .primary))
                        .accessibilityLabel(hidden ? "金额已隐藏" : sign + LedgerFormat.money(entry.amountCents))
                        .privacySensitive()
                }
                Text(info.account)
                if !entry.note.isEmpty { Text(entry.note).lineLimit(2) }
                Text(LedgerFormat.date(entry.date, time: true))
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
