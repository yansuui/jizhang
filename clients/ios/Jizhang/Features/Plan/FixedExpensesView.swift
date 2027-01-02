import SwiftUI

@MainActor struct FixedExpenseSummary: View {
    @ObservedObject var api: APIClient
    @ObservedObject var resource: LedgerResource<FixedExpenseBook>
    @ObservedObject private var privacy = HomePrivacyStore.shared

    var body: some View {
        NavigationLink { FixedExpensesView(api: api).id(api.identity) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(FixedExpenseBook.title, systemImage: "calendar.badge.clock")
                    Spacer()
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }.font(.subheadline.weight(.semibold))
                if let error = resource.error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                } else if let book = resource.value {
                    if book.items.isEmpty && book.occurrences.isEmpty {
                        Text("添加房租、会员等周期支出，提前查看扣款日期。").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        FixedExpenseTotals(book: book, hidden: privacy.isBalanceHidden)
                        if let next = book.upcoming.first(where: { $0.reminder }) {
                            Label((privacy.isBalanceHidden ? "续订提醒" : next.name) + " · " + next.schedule,
                                  systemImage: "bell.fill").font(.footnote)
                        }
                        if book.due || !book.pending.isEmpty {
                            Text("有到期支出待核对").font(.footnote.weight(.medium))
                        }
                    }
                } else { Text("正在读取预计支出…").font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("plan.fixedExpenses")
    }
}

private struct FixedExpenseTotals: View {
    let book: FixedExpenseBook
    let hidden: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("本月预计 " + (hidden ? "••••" : LedgerFormat.wrappingMoney(book.estimatedCents)))
                .font(.headline)
            Text("已核对实支 " + (hidden ? "••••" : LedgerFormat.wrappingMoney(book.actualCents)))
                .font(.subheadline).foregroundStyle(.secondary)
        }.monospacedDigit().privacySensitive()
    }
}

@MainActor struct FixedExpensesView: View {
    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: FixedExpenseStore
    @Environment(\.scenePhase) private var phase
    @State private var review: FixedExpenseOccurrence?
    @State private var bill: LedgerBillSelection?
    @State private var skipping: FixedExpenseRule?

    private let pendingScope: LedgerMonthlyReport.PendingScope?

    init(api: APIClient, pendingScope: LedgerMonthlyReport.PendingScope? = nil) {
        self.api = api
        self.pendingScope = pendingScope
        _store = StateObject(wrappedValue: FixedExpenseStore(api: api))
    }

    private var hidden: Bool { privacy.isBalanceHidden }
    private func money(_ amount: Int64) -> String { hidden ? "••••" : LedgerFormat.wrappingMoney(amount) }

    var body: some View {
        List {
            if store.busy { LedgerLoadingView(title: "正在核对周期支出…") }
            if let notice = store.notice {
                Section {
                    Text(notice)
                    Button(store.pending == nil ? "重新读取" : "核对回执") { Task { await store.load() } }
                    if store.canRetry && pendingScope == nil {
                        Button("用原编号重试") { Task { await store.load(retry: true) } }
                    }
                }.disabled(store.busy).jizhangThemedRow()
            }
            if let book = store.book {
                if let scope = pendingScope {
                    if hidden || scope.userId != book.userId {
                        Text("请返回月报，确认当前账号并显示金额。").jizhangThemedRow()
                    } else {
                        pendingSection(book)
                    }
                } else {
                    overview(book)
                    pendingSection(book)
                    rulesSection(book)
                    historySection(book)
                }
            }
        }
        .jizhangThemedList()
        .navigationTitle(pendingScope == nil ? FixedExpenseBook.title : "固定支出待核对")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: api.ledgerRevision) { await store.load() }
        .refreshable { await store.load() }
        .onChange(of: phase) { _, value in
            if value == .active && review == nil && bill == nil { Task { await store.load() } }
        }
        .sheet(item: $review) { item in
            if let book = store.book {
                FixedExpenseReview(api: api, store: store, user: book.userId, item: item)
            }
        }
        .sheet(item: $bill) { selection in LedgerLinkedBillDetail(api: api, id: selection.id) }
        .confirmationDialog("仅跳过这一期，后续日期不变。请另行在商家处处理实际扣款。",
                            isPresented: Binding(get: { skipping != nil }, set: { if !$0 { skipping = nil } }),
                            titleVisibility: .visible, presenting: skipping) { rule in
            Button("跳过 " + LedgerFormat.date(rule.nextDueDate), role: .destructive) { submit(.skip(rule)) }
        }
    }

    private func submit(_ action: FixedExpenseWrite.Action) {
        guard let book = store.book, store.writable, !hidden else { return }
        let write = FixedExpenseWrite(user: book.userId, action: action)
        Task { await store.confirm(write) }
    }

    private func overview(_ book: FixedExpenseBook) -> some View {
        Section {
            FixedExpenseTotals(book: book, hidden: hidden)
            VStack(alignment: .leading, spacing: 4) {
                Text("全部支出 " + money(book.budgetUsedCents)).monospacedDigit().privacySensitive()
                if let total = book.budgetTotalCents {
                    Text("月预算 " + money(total)).monospacedDigit().privacySensitive()
                }
            }.font(.subheadline)
            NavigationLink { LedgerRecurringView(api: api).id(api.identity) } label: {
                Label("新增、修改或暂停周期规则", systemImage: "repeat")
            }.disabled(!store.writable || hidden)
        } header: {
            Text(LedgerFormat.monthDisplay(book.month))
        } footer: {
            Text(hidden ? "金额已隐藏。请先在首页显示金额再核对或管理规则。" :
                "预计按计划日期和原金额计算。已核对实支按实际账单日期统计，已包含在全部支出中。预计不占预算。删除规则可取消后续计划，实际订阅需在商家处取消。")
        }.jizhangThemedRow()
    }

    @ViewBuilder private func pendingSection(_ book: FixedExpenseBook) -> some View {
        let rows = pendingScope?.pending(in: book) ?? book.pending
        if pendingScope != nil || book.due || !rows.isEmpty {
            Section {
                if let scope = pendingScope {
                    Text(LedgerFormat.monthDisplay(scope.month) + (scope.accountId == nil ? " · 全部账户" : " · 所选账户"))
                        .font(.subheadline.weight(.semibold))
                    if rows.isEmpty {
                        Text("该月已无待核对项。")
                    } else if rows.count != scope.count {
                        Text("待核对数量已变化，请以最新列表为准。").font(.footnote)
                    }
                    if store.pending != nil {
                        Text("还有操作待核对回执，请前往「计划 → 固定支出与订阅」处理。").font(.footnote)
                    }
                } else if book.due {
                    Button("生成到期支出待确认项") { submit(.generate) }.disabled(hidden || !store.writable)
                }
                ForEach(rows) { item in
                    Button { review = item } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            occurrenceLabel(item)
                            Text(item.disabled ? "账户已停用" : "核对已有账单、记一笔或跳过")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.disabled(hidden || item.disabled || !store.writable)
                }
            } header: {
                Text("到期待核对")
            } footer: {
                Text(pendingScope == nil
                     ? "每条规则最多补最近 12 期。生成不入账。已导入的扣款可直接关联，避免重复记录。"
                     : "按计划日期列出本月已生成的待确认项。先核对原单，已入账的扣款可以直接关联。")
            }.jizhangThemedRow()
        }
    }

    private func rulesSection(_ book: FixedExpenseBook) -> some View {
        Section {
            if book.items.isEmpty { Text("暂无周期支出，可从上方新增规则。").foregroundStyle(.secondary) }
            ForEach(book.upcoming) { rule in
                DisclosureGroup {
                    Text("本月预计 " + money(rule.estimatedCents)).monospacedDigit().privacySensitive()
                    Picker("续订提醒", selection: Binding(
                        get: { rule.reminderDays ?? -1 },
                        set: { days in submit(.reminder(rule, days < 0 ? nil : days)) }
                    )) {
                        Text("关闭").tag(-1)
                        Text("当天").tag(0)
                        ForEach(1...30, id: \.self) { days in Text("提前 \(days) 天").tag(days) }
                    }.pickerStyle(.menu).disabled(hidden || !store.writable)
                    if rule.canSkip {
                        Button("跳过下一期") { skipping = rule }.disabled(hidden || !store.writable)
                    } else if rule.dueCount > 0 {
                        Text("请先生成到期项目，再逐笔核对或跳过。").font(.footnote)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(hidden ? "周期支出" : rule.name).font(.headline)
                        Text(rule.accountName + " · " + rule.frequency.title + " " + money(rule.amountCents))
                            .font(.subheadline).monospacedDigit().privacySensitive()
                        if rule.reminder { Label(rule.schedule, systemImage: "bell.fill").font(.footnote.bold()) }
                        else { Text(rule.schedule).font(.footnote).foregroundStyle(.secondary) }
                        if rule.hasOlderDue { Text("更早期次未补齐，预计可能不完整").font(.footnote) }
                    }.padding(.vertical, 4)
                }
            }
        } header: {
            Text("扣款安排")
        } footer: {
            Text("提醒只在应用内显示。暂停会停止后续预计，已生成的待确认项仍保留。修改金额只影响尚未生成的期次。")
        }.jizhangThemedRow()
    }

    private func occurrenceLabel(_ item: FixedExpenseOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hidden ? "周期支出" : item.note).font(.headline)
            Text(LedgerFormat.date(item.plannedDate) + " · 预计 " + money(item.amountCents))
                .font(.subheadline).monospacedDigit().privacySensitive()
            Text(item.accountName + " · " + item.categoryName).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func historySection(_ book: FixedExpenseBook) -> some View {
        let rows = book.occurrences.filter { $0.status != .pending }
        if !rows.isEmpty {
            Section("本月相关记录") {
                ForEach(rows) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        occurrenceLabel(item)
                        if item.status == .ignored { Text("已跳过").font(.footnote) }
                        else if let id = item.transactionId, let date = item.actualDate, let actual = item.actualCents {
                            Button(LedgerFormat.date(date) + " · 实支 " + money(actual)) {
                                bill = LedgerBillSelection(id: id)
                            }.disabled(hidden).privacySensitive()
                        } else { Text("关联支出已删除或变更，请核对原账单。").font(.footnote) }
                    }
                }
            }.jizhangThemedRow()
        }
    }
}

@MainActor private struct FixedExpenseReview: View {
    let api: APIClient
    @ObservedObject var store: FixedExpenseStore
    let user: String
    let item: FixedExpenseOccurrence
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var options: [FixedExpenseCandidate] = []
    @State private var revision: String?
    @State private var hasMore = true
    @State private var loading = false
    @State private var error: String?
    @State private var decision: FixedExpenseWrite.Action?

    var body: some View {
        NavigationStack {
            List {
                if privacy.isBalanceHidden {
                    Text("请先在首页显示金额再核对。")
                } else {
                    Section {
                        Text(item.note).font(.headline)
                        Text(item.accountName + " · " + item.categoryName)
                        Text(LedgerFormat.date(item.plannedDate) + " · 预计 " + LedgerFormat.wrappingMoney(item.amountCents))
                    }.jizhangThemedRow()
                    candidates
                    Section {
                        Button("尚未记录，新增支出") {
                            if let revision { decision = .confirm(item, revision: revision) }
                        }.disabled(loading || hasMore || error != nil || revision == nil)
                        Button("跳过本期") { decision = .ignore(item) }
                    } footer: {
                        Text("先查看全部候选。金额不同也能关联。若已在其他账户或日期入账，请核实后跳过本期。")
                    }.jizhangThemedRow()
                }
            }
            .jizhangThemedList()
            .disabled(!store.writable)
            .navigationTitle("核对本期扣款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .task { await load() }
            .confirmationDialog("核对本期扣款", isPresented: Binding(
                get: { decision != nil }, set: { if !$0 { decision = nil } }
            ), titleVisibility: .visible, presenting: decision) { action in
                Button(confirmTitle(action)) {
                    guard !privacy.isBalanceHidden, store.writable else { return }
                    let write = FixedExpenseWrite(user: user, action: action)
                    dismiss()
                    Task { await store.confirm(write) }
                }
            }
        }
    }

    private var candidates: some View {
        Section {
            ForEach(options) { candidate in
                Button { decision = .match(item, candidate) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(candidate.categoryName + " · " + LedgerFormat.wrappingMoney(candidate.amountCents))
                            .font(.headline.monospacedDigit())
                        Text(LedgerFormat.date(candidate.date, time: true)).font(.subheadline)
                        if !candidate.note.isEmpty { Text(candidate.note).font(.footnote) }
                        Text(candidate.amountCents == item.amountCents ? "关联此账单" : "金额有变化，核对此账单")
                            .font(.footnote.weight(.medium))
                    }.privacySensitive()
                }
            }
            if loading { ProgressView() }
            else if let error {
                Text(error).foregroundStyle(.red)
                Button("重新读取") { Task { await load(reset: true) } }
            } else if hasMore { Button("加载更多") { Task { await load() } } }
            else if options.isEmpty { Text("未找到可关联的支出。").foregroundStyle(.secondary) }
        } header: {
            Text("同账户前后 3 天的已有支出")
        } footer: {
            Text("含导入和手动记录。关联仅标记本期已核对，不会修改原单或再次记账。")
        }.jizhangThemedRow()
    }

    private func confirmTitle(_ action: FixedExpenseWrite.Action) -> String {
        switch action {
        case .match(_, let source):
            return "只关联 " + LedgerFormat.date(source.date, time: true) + " 的 " + LedgerFormat.money(source.amountCents)
        case .confirm: return "确认新增支出 " + LedgerFormat.money(item.amountCents)
        default: return "确认跳过本期"
        }
    }

    private func load(reset: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if reset { options = []; hasMore = true; revision = nil }
        error = nil
        do {
            let path = LedgerURL.path(FixedExpenseBook.path + "/candidates",
                                      [("occurrenceId", item.id), ("offset", String(options.count))])
            let result: FixedExpenseCandidates = try await api.request(path, expectedStatus: 200)
            guard result.valid(user: user, item: item, start: options.count),
                  revision == nil || revision == result.revision,
                  Set(options.map(\.id)).isDisjoint(with: result.items.map(\.id)) else { throw LedgerDataError.invalidResponse }
            revision = result.revision
            options += result.items
            hasMore = result.hasMore
        } catch { self.error = error.localizedDescription }
    }
}
