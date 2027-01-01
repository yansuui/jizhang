import SwiftUI

@MainActor struct LedgerSpendingHabitsView: View {
    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.jizhangAccountScope) private var scope
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var scheme
    @StateObject private var store: LedgerSpendingHabitsStore
    @State private var rolling = false
    @State private var byTime = false
    @State private var confirmation: String?
    @State private var source: LedgerStatisticsReport?
    private let initial: LedgerStatisticsFilter
    private let accountName: String?

    init(api: APIClient, filter: LedgerStatisticsFilter, source: LedgerStatisticsReport?, accountName: String?) {
        self.api = api
        initial = filter
        self.accountName = accountName
        _source = State(initialValue: source)
        _store = StateObject(wrappedValue: LedgerSpendingHabitsStore(api: api))
    }

    private var selection: LedgerStatisticsFilter {
        rolling ? LedgerStatisticsFilter(period: .last30, accountID: initial.accountID) : initial
    }

    private struct ReadKey: Equatable {
        let scope: String
        let revision: Int
        let hidden: Bool
        let rolling: Bool
    }

    var body: some View {
        let palette = preset.palette(for: scheme)
        let key = ReadKey(scope: scope, revision: api.ledgerRevision, hidden: privacy.isBalanceHidden, rolling: rolling)
        List {
            if privacy.isBalanceHidden {
                Section {
                    Label("消费金额、频次、分类和明细已隐藏", systemImage: "eye.slash")
                    Text("点右上角可恢复显示，与首页共用隐私设置。").font(.footnote).foregroundStyle(.secondary)
                }.jizhangThemedRow()
            } else {
                if initial.period != .last30 {
                    Picker("对照范围", selection: $rolling) {
                        Text("报表区间").tag(false)
                        Text("近 30 天").tag(true)
                    }.pickerStyle(.segmented).jizhangThemedRow()
                }
                if let report = store.visible(scope: scope), store.filter == selection {
                    overview(report)
                    analysis(report)
                    breakdown(report)
                } else if let error = store.error {
                    LedgerErrorView(message: error, showingPrevious: false) {
                        Task { await refresh() }
                    }.jizhangThemedRow()
                } else {
                    LedgerLoadingView(title: "正在核对两期支出…").jizhangThemedRow()
                }
            }
        }
        .jizhangThemedList()
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .navigationTitle("消费习惯分析")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { privacy.toggleBalanceHidden() } label: {
                    Image(systemName: privacy.isBalanceHidden ? "eye.slash" : "eye")
                }.accessibilityLabel(privacy.isBalanceHidden ? "显示金额" : "隐藏金额")
            }
        }
        .task(id: key) {
            confirmation = nil
            if key.hidden { store.reset(); return }
            if store.visible(scope: key.scope) != nil && store.filter == selection { return }
            let snapshot = rolling ? nil : source
            source = nil
            await store.load(filter: selection, source: snapshot, scope: key.scope)
        }
        .refreshable { await refresh() }
        .confirmationDialog("让 AI 选出值得核对的变化？", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { revision in
            Button("发送匿名汇总") {
                guard !privacy.isBalanceHidden else { return }
                Task { await store.analyze(scope: scope, confirmedRevision: revision) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("仅向已配置的 AI 发送区间天数、分组金额和频次等汇总。分类用代号表示，不发送账户、备注或逐笔记录。只选读变化，不会改账。")
        }
    }

    private func refresh() async {
        guard !privacy.isBalanceHidden else { return }
        confirmation = nil
        await store.load(filter: selection, source: nil, scope: scope)
    }

    private func overview(_ report: LedgerSpendingHabits) -> some View {
        Section {
            NavigationLink {
                entries(report, report.total)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Text("本期支出").font(.subheadline).foregroundStyle(.secondary)
                    Text(LedgerFormat.wrappingMoney(report.total.current.amountCents))
                        .font(.system(.title, design: .rounded).weight(.bold)).monospacedDigit()
                    Text(report.total.current.detail).font(.subheadline)
                    Divider()
                    Text("上期支出 " + LedgerFormat.wrappingMoney(report.total.previous.amountCents)).font(.headline)
                    Text(report.total.previous.detail).font(.subheadline)
                    if let change = report.total.change {
                        Text(change.description(.amount) + " · " + change.description(.combined))
                            .font(.callout.weight(.semibold))
                    } else if let message = report.total.limitation?.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            }.accessibilityHint("核对两期全部支出")
            DisclosureGroup("退款与净消费") {
                ForEach(LedgerSpendingHabits.Side.allCases, id: \.self) { side in
                    let facts = side == .current ? report.current : report.previous
                    Text(side.title + "到账退款 " + LedgerFormat.wrappingMoney(facts.refundIncomeCents)
                         + "，净消费 " + LedgerFormat.wrappingMoney(facts.netConsumptionCents))
                        .font(.subheadline).monospacedDigit()
                }
                Text("净消费为原始支出减到账退款。分类、时段与笔数按原始支出核对，不含转账。").font(.footnote)
            }
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                Text((report.accountId == nil ? "全部账户" : accountName ?? "所选账户") + " · 北京时间")
                Text("本期 " + report.window.label)
                Text("上期 " + report.previousWindow.label)
            }.textCase(nil)
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if report.current.futureCount + report.previous.futureCount > 0 {
                    Text("本期含 \(report.current.futureCount) 笔未来日期支出，上期含 \(report.previous.futureCount) 笔。")
                }
                Text("每周笔数按区间天数折算。仅反映已记账的消费，缺记和补记会影响对比。")
            }
        }.jizhangThemedRow().privacySensitive()
    }

    @ViewBuilder private func analysis(_ report: LedgerSpendingHabits) -> some View {
        if report.canAnalyze {
            Section {
                if let review = store.review {
                    ForEach(review.picks) { pick in
                        if let group = report.groups.first(where: { $0.id == pick.id }), let change = group.change {
                            NavigationLink {
                                entries(report, group)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(group.title).font(.headline)
                                    Text(change.description(pick.focus)).font(.subheadline.weight(.medium))
                                    Text(pick.review.question).font(.footnote).foregroundStyle(.secondary)
                                }.padding(.vertical, 4)
                            }
                        }
                    }
                }
                if let message = store.reviewError { Text(message).font(.footnote) }
                if store.analyzing {
                    ProgressView("正在选读变化…")
                } else {
                    Button { confirmation = report.revision } label: {
                        Label(store.review == nil ? "请 AI 选读变化" : "重新选读", systemImage: "sparkles")
                            .frame(minHeight: 44)
                    }.accessibilityIdentifier("habits.review")
                }
            } header: {
                Text("AI 选读")
            } footer: {
                Text("AI 从可比汇总中选出最多三项变化和核对问题。点击可查原单，问题不代表已确认原因。")
            }.jizhangThemedRow().privacySensitive()
        } else if report.total.limitation == nil {
            Text("可比较的分组没有金额、周频次或笔均变化，无需发送给 AI。").font(.footnote).jizhangThemedRow()
        } else if initial.period != .last30 && !rolling {
            Text("可切换到近 30 天核对。两期样本足够且有可比变化时，才能请 AI 选读。")
                .font(.footnote).jizhangThemedRow()
        }
    }

    private func breakdown(_ report: LedgerSpendingHabits) -> some View {
        Section {
            Picker("消费分组", selection: $byTime) {
                Text("按分类").tag(false)
                Text("按时段").tag(true)
            }.pickerStyle(.segmented)
            if report.categories.isEmpty {
                Text("两期都没有支出记录。").foregroundStyle(.secondary)
            } else {
                ForEach(byTime ? report.slots : report.categories) { group in
                    NavigationLink {
                        entries(report, group)
                    } label: {
                        HabitGroupLabel(group: group)
                    }
                }
            }
        } header: {
            Text("两期对照")
        } footer: {
            Text(byTime
                 ? "按北京时间划分，含起点不含终点。恰好零点可能来自只有日期的导入，单列核对。"
                 : "各组两期均结束、各有至少 3 笔且分布在至少 2 天，才展示变化。点分类查看原单。")
        }.jizhangThemedRow().privacySensitive()
    }

    private func entries(_ report: LedgerSpendingHabits, _ group: LedgerSpendingHabits.Group) -> some View {
        LedgerHabitEntriesView(api: api, filter: store.filter, report: report, group: group, revision: store.revision)
            .id(report.revision + "|" + group.id)
    }
}

private struct HabitGroupLabel: View {
    let group: LedgerSpendingHabits.Group

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(group.title).font(.headline)
            ForEach(LedgerSpendingHabits.Side.allCases, id: \.self) { side in
                let sample = group.sample(side)
                Text(side.title + " " + LedgerFormat.wrappingMoney(sample.amountCents) + " · \(sample.count) 笔")
                    .font(.subheadline).monospacedDigit()
                if group.change != nil {
                    let peak = max(group.current.amountCents, group.previous.amountCents)
                    let share = peak > 0 ? CGFloat(sample.amountCents) / CGFloat(peak) : 0
                    GeometryReader { bounds in
                        Capsule().fill(Color.secondary.opacity(0.12)).overlay(alignment: .leading) {
                            Capsule().fill(side == .current ? Color.accentColor : Color.secondary)
                                .frame(width: max(0, bounds.size.width * share))
                        }
                    }.frame(height: 6).accessibilityHidden(true)
                }
            }
            if let change = group.change {
                Text(change.description(.amount) + " · " + change.description(.frequency)).font(.footnote.weight(.medium))
            } else if let reason = group.limitation {
                Text(reason.message).font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 5).fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor private struct LedgerHabitEntriesView: View {
    @ObservedObject var api: APIClient
    let filter: LedgerStatisticsFilter
    let report: LedgerSpendingHabits
    let group: LedgerSpendingHabits.Group
    @State private var period: LedgerSpendingHabits.Side
    @State private var bill: LedgerBillSelection?
    @StateObject private var store = LedgerHabitEntriesStore()
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.jizhangAccountScope) private var scope
    private let revision: Int

    init(api: APIClient, filter: LedgerStatisticsFilter, report: LedgerSpendingHabits,
         group: LedgerSpendingHabits.Group, revision: Int) {
        self.api = api
        self.filter = filter
        self.report = report
        self.group = group
        self.revision = revision
        _period = State(initialValue: group.current.count > 0 ? .current : .previous)
    }

    private var visible: Bool {
        api.hasSession && !privacy.isBalanceHidden && api.ledgerRevision == revision &&
            scope == api.baseURL.absoluteString + "|" + report.userId
    }

    var body: some View {
        List {
            if visible {
                Section {
                    Picker("明细区间", selection: $period) {
                        ForEach(LedgerSpendingHabits.Side.allCases, id: \.self) { side in
                            Text(side.title).tag(side)
                        }
                    }.pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(group.title).font(.headline)
                        Text(report.range(period).label + " · 北京时间").font(.footnote).foregroundStyle(.secondary)
                        Text(LedgerFormat.wrappingMoney(group.sample(period).amountCents)).font(.title2.bold())
                        Text(group.sample(period).detail).font(.subheadline)
                    }.padding(.vertical, 5)
                }.jizhangThemedRow()
                Section("支出原单") {
                    if store.side == period {
                        if let error = store.error {
                            Text(error)
                            Button("重新核对") { Task { await load() } }
                        } else {
                            ForEach(store.items) { row in
                                Button { bill = LedgerBillSelection(id: row.id) } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(row.categoryName + " · " + row.accountName).font(.headline)
                                        Text(LedgerFormat.wrappingMoney(row.amountCents)).monospacedDigit()
                                        Text(LedgerFormat.date(row.date, time: true)).font(.footnote).foregroundStyle(.secondary)
                                    }.padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                            if store.loading { ProgressView("正在读取原单…") }
                            else if store.items.isEmpty { Text("这一期没有对应支出。") }
                            else if store.items.count < group.sample(period).count {
                                Button("继续加载") { Task { await load(more: true) } }
                            }
                        }
                    }
                }.jizhangThemedRow()
            } else {
                Text(privacy.isBalanceHidden ? "金额已隐藏" : "账本已变化，请返回刷新。")
            }
        }
        .jizhangThemedList().privacySensitive()
        .navigationTitle("核对支出").navigationBarTitleDisplayMode(.inline)
        .task(id: period) { await load() }
        .onChange(of: visible) { _, value in if !value { bill = nil } }
        .sheet(item: $bill) { selected in
            if visible { LedgerReadOnlyBill(api: api, id: selected.id).id(api.identity) }
        }
    }

    private func load(more: Bool = false) async {
        guard visible else { return }
        await store.load(api: api, filter: filter, report: report, group: group, period: period, more: more)
    }
}
