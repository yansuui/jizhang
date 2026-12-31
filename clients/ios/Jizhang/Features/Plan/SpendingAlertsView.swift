import SwiftUI

@MainActor struct SpendingAlertsSummary: View {
    @ObservedObject var api: APIClient
    @ObservedObject var resource: LedgerResource<SpendingAlertsPage>
    @ObservedObject private var privacy = HomePrivacyStore.shared

    private var subtitle: String {
        if let error = resource.error { return error }
        guard let page = resource.value else { return "正在读取本月提醒…" }
        guard page.settings.active else { return "提醒已关闭，点此调整设置" }
        guard page.total > 0 else { return "本月暂无待核对的消费" }
        return privacy.isBalanceHidden ? "本月有消费待核对" : "本月有 \(page.total) 条待核对"
    }

    var body: some View {
        NavigationLink { SpendingAlertsView(api: api).id(api.identity) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Label(SpendingAlertsPage.title, systemImage: "bell.badge")
                    Spacer()
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }.font(.subheadline.weight(.semibold))
                Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("plan.spendingAlerts")
    }
}

@MainActor struct SpendingAlertsView: View {
    private struct Editor: Identifiable {
        let page: SpendingAlertsPage
        var id: String { page.snapshot }
    }

    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: SpendingAlertsStore
    @State private var month: String?
    @State private var editor: Editor?
    @State private var ignoring: SpendingAlertWrite?
    @State private var bill: LedgerBillSelection?
    @Environment(\.jizhangAccountScope) private var scope
    @Environment(\.scenePhase) private var phase
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(api: APIClient) {
        self.api = api
        _store = StateObject(wrappedValue: SpendingAlertsStore(api: api))
    }

    private var hidden: Bool { privacy.isBalanceHidden }
    private var canAct: Bool { !hidden && store.writable && (month == nil || month == store.list?.first.month) }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            overview
            if let message = store.error {
                Section {
                    Text(message)
                    Button("重新读取") { Task { await reload() } }.disabled(store.busy)
                }.jizhangThemedRow()
            } else if let list = store.list, month == nil || list.first.month == month {
                results(list)
            } else if store.loading {
                LedgerLoadingView(title: "正在读取消费提醒…").jizhangThemedRow()
            }
        }
        .jizhangThemedList()
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .navigationTitle(SpendingAlertsPage.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if let page = store.list?.first { editor = Editor(page: page) }
                } label: { Label("提醒设置", systemImage: "slider.horizontal.3") }
                .disabled(!canAct).accessibilityIdentifier("spendingAlerts.settings")
            }
        }
        .task(id: (month ?? "current") + ":" + String(api.ledgerRevision)) { await reload() }
        .refreshable { await reload() }
        .onChange(of: phase) { _, value in
            if value == .background { ignoring = nil; bill = nil }
            if value == .active { Task { await reload() } }
        }
        .onChange(of: hidden) { _, value in
            if value { editor = nil; ignoring = nil; bill = nil }
        }
        .sheet(item: $editor) { selected in
            SpendingAlertEditor(page: selected.page) { change in submit(change) }
        }
        .sheet(item: $bill) { selected in
            SpendingAlertBill(api: api, id: selected.id).id(api.identity)
        }
        .confirmationDialog("忽略这条提醒？", isPresented: Binding(
            get: { ignoring != nil }, set: { if !$0 { ignoring = nil } }
        ), titleVisibility: .visible, presenting: ignoring) { change in
            Button("确认忽略") { _ = submit(change) }.disabled(!canAct)
            Button("取消", role: .cancel) {}
        } message: { Text("只隐藏这条提醒。原账单和账户余额保持不变。") }
    }

    private func reload() async { await store.load(month: month, scope: scope) }

    private func submit(_ change: SpendingAlertWrite) -> Bool {
        guard canAct, phase == .active else { return false }
        Task { await store.submit(change) }
        return true
    }

    private var overview: some View {
        Section {
            if let selected = month ?? store.list?.first.month {
                HStack {
                    Button { month = MonthlyBudgetSnapshot.shifted(selected, by: -1) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("上一月").disabled(selected == "2000-01")
                    Spacer(minLength: 0)
                    Text(LedgerFormat.monthDisplay(selected)).font(.headline).monospacedDigit()
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { month = MonthlyBudgetSnapshot.shifted(selected, by: 1) } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("下一月").disabled(selected == "9999-12")
                }.buttonStyle(.borderless).disabled(store.saving)
            }
            if month != nil { Button("回到本月") { month = nil }.disabled(store.saving) }
            if let notice = store.notice { Text(notice).font(.subheadline) }
            if store.saving { ProgressView("正在保存…") }
            if hidden { Text("金额已隐藏。请先在首页显示金额再核对或调整设置。").font(.subheadline) }
        } footer: {
            Text("按北京时间统计整月已记支出，含未来日期的账单。转账不计入支出，退款计入收入。提醒仅供核对，不会改动账单。")
        }.jizhangThemedRow()
    }

    @ViewBuilder private func results(_ list: SpendingAlertsList) -> some View {
        let page = list.first
        if list.items.isEmpty {
            Section {
                if page.settings.active {
                    Label("这个月暂无待核对的消费", systemImage: "checkmark.circle").font(.headline)
                    if page.settings.spikePercent != nil {
                        Text("分类突增只在该分类本月及此前三个月各有至少 3 笔支出时判断。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Label(page.settings.enabled ? "各类提醒均已关闭" : "消费异常提醒已关闭", systemImage: "bell.slash")
                    Button("调整提醒设置") { editor = Editor(page: page) }.disabled(!canAct)
                }
            }.jizhangThemedRow()
        } else {
            Section {
                Text(hidden ? "待核对的提醒" : "\(page.total) 条待核对").font(.headline)
            }.jizhangThemedRow()
            ForEach(list.items) { alert in
                Section {
                    SpendingAlertReason(alert: alert, settings: page.settings, hidden: hidden)
                    if !hidden {
                        if alert.kind == .spike || alert.kind == .budget {
                            Text("最近的相关支出（最多 3 笔）").font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(alert.transactions) { source in
                            Button { bill = LedgerBillSelection(id: source.id) } label: {
                                original(source)
                            }.buttonStyle(.plain).disabled(!canAct)
                        }
                        Button("忽略这条提醒") { ignoring = SpendingAlertWrite(page, .ignore(alert.id)) }
                            .font(.subheadline).disabled(!canAct)
                    }
                }.jizhangThemedRow()
            }
            if list.hasMore && !hidden {
                Section {
                    Button(store.loading ? "正在读取…" : "加载更多提醒") { Task { await store.next() } }
                        .disabled(store.busy)
                } footer: {
                    Text("已显示 \(list.items.count) / \(page.total) 条")
                }.jizhangThemedRow()
            }
        }
    }

    private func original(_ source: SpendingAlert.Original) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(source.categoryName + " · " + LedgerFormat.wrappingMoney(source.amountCents))
                    .font(.subheadline.weight(.medium)).monospacedDigit()
                Text(source.accountName + " · " + LedgerFormat.date(source.date, time: true))
                    .font(.footnote).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
        }.frame(minHeight: 44).contentShape(Rectangle()).privacySensitive().accessibilityHint("只读查看原账单")
    }
}

private struct SpendingAlertReason: View {
    let alert: SpendingAlert
    let settings: SpendingAlertSettings
    let hidden: Bool

    private var heading: (title: String, symbol: String) {
        switch alert.kind {
        case .large: return ("大额支出", "banknote")
        case .duplicate: return ("疑似重复", "square.on.square")
        case .spike: return ("分类突增", "chart.line.uptrend.xyaxis")
        case .budget: return ("预算风险", "gauge.with.dots.needle.67percent")
        }
    }

    private var amount: String {
        let value = LedgerFormat.wrappingMoney(alert.amountCents)
        let category = alert.categoryName ?? "月预算"
        switch alert.kind {
        case .duplicate: return category + " · 每笔 " + value
        case .budget: return category + " · 已用 " + value
        default: return category + " · " + value
        }
    }

    private var explanation: String {
        let baseline = alert.baselineCents.map(LedgerFormat.wrappingMoney) ?? ""
        switch alert.kind {
        case .large: return "单笔提醒金额为 " + baseline + "。"
        case .duplicate:
            if alert.transactions.allSatisfy({ LedgerFormat.timeOnly($0.date) == "00:00" }) {
                return "两笔同账户、同分类的等额支出都记在零点。部分导入记录只保留日期，请核对两张原单。"
            }
            return "同一账户和分类在 \(settings.duplicateMinutes ?? 0) 分钟内记有两笔等额支出，请核对两张原单。"
        case .spike:
            return "前三个月月均约 \(baseline)，提醒线为月均的 \(settings.spikePercent ?? 0)%。本月及前三个月各有至少 3 笔支出。"
        case .budget:
            if alert.baselineCents == 0 { return "限额为零，已发生支出。" }
            if let limit = alert.baselineCents, alert.amountCents >= limit { return "已达到或超过限额 " + baseline + "。" }
            return "限额为 \(baseline)，已使用至少 \(settings.budgetPercent ?? 0)%。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(heading.title, systemImage: heading.symbol).font(.headline)
            Text(hidden ? "••••" : amount).font(.headline).monospacedDigit()
                .accessibilityLabel(hidden ? "金额已隐藏" : amount)
            if !hidden { Text(explanation).font(.footnote).foregroundStyle(.secondary) }
        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 5).privacySensitive()
    }
}

/// Reuse the actual bill and refund trail, without providing edit, delete or allocation actions.
@MainActor private struct SpendingAlertBill: View {
    let api: APIClient
    let id: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var metadata = LedgerResource<LedgerMetadata>()

    var body: some View {
        Group {
            if privacy.isBalanceHidden { Text("金额已隐藏") }
            else if let value = metadata.value {
                LedgerBillDetailCard(api: api, transactionID: id, metadata: value,
                                     onClose: { dismiss() }, readOnly: true).padding(16)
            } else if let error = metadata.error {
                LedgerErrorView(message: error, showingPrevious: false) { Task { await load() } }
            } else { LedgerLoadingView() }
        }.task { await load() }.presentationDragIndicator(.visible)
    }

    private func load() async {
        guard !privacy.isBalanceHidden else { return }
        await metadata.load { try await LedgerMetadata.load(api: api) }
    }
}

@MainActor struct SpendingAlertEditor: View {
    let page: SpendingAlertsPage
    let onSave: (SpendingAlertWrite) -> Bool
    @State private var draft: SpendingAlertDraft
    @State private var error: String?
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.dismiss) private var dismiss

    init(page: SpendingAlertsPage, onSave: @escaping (SpendingAlertWrite) -> Bool) {
        self.page = page
        self.onSave = onSave
        _draft = State(initialValue: SpendingAlertDraft(page.settings))
    }

    var body: some View {
        NavigationStack {
            Form {
                if privacy.isBalanceHidden {
                    Text("金额已隐藏。请先在首页显示金额再调整设置。")
                } else {
                    Section {
                        Toggle("启用消费异常提醒", isOn: $draft.enabled)
                    } footer: {
                        Text("只在应用内提醒。设置适用于当前账本的所有月份。关闭总开关会保留上次保存的分项设置。")
                    }.jizhangThemedRow()
                    if draft.enabled {
                        rule("大额支出", enabled: $draft.largeOn, value: $draft.large, label: "单笔达到（元）",
                             hint: "金额需大于零，最多两位小数。", money: true)
                        rule("疑似重复", enabled: $draft.duplicateOn, value: $draft.duplicate, label: "间隔不超过（分钟）",
                             hint: "填写 1 至 60。核对同一账户和分类中相邻的等额支出，跨月时归入较晚一笔所在月。")
                        rule("分类突增", enabled: $draft.spikeOn, value: $draft.spike, label: "达到前三个月月均的百分比（%）",
                             hint: "填写 101 至 1000。200 表示达到月均的两倍。该分类本月及前三个月各有至少 3 笔支出才提醒。")
                        rule("预算风险", enabled: $draft.budgetOn, value: $draft.budget, label: "已用预算比例（%）",
                             hint: "填写 1 至 100。适用于已设置的月预算和分类限额。限额为零时，有支出就提醒。")
                    }
                }
            }
            .jizhangThemedList()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("提醒设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(privacy.isBalanceHidden)
                }
            }
            .alert("请检查提醒设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("知道了", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func rule(_ name: String, enabled: Binding<Bool>, value: Binding<String>, label: String,
                      hint: String, money: Bool = false) -> some View {
        Section {
            Toggle(name, isOn: enabled)
            if enabled.wrappedValue {
                VStack(alignment: .leading, spacing: 6) {
                    Text(label).font(.subheadline).foregroundStyle(.secondary)
                    TextField(label, text: value).keyboardType(money ? .decimalPad : .numberPad)
                        .monospacedDigit().accessibilityLabel(label).privacySensitive()
                }
            }
        } footer: { Text(hint) }.jizhangThemedRow()
    }

    private func save() {
        guard !privacy.isBalanceHidden else { return }
        do {
            let settings = try draft.validated()
            if settings != page.settings && !onSave(SpendingAlertWrite(page, .settings(settings))) {
                error = "暂时无法保存。请等待刷新完成，或关闭设置后重新读取提醒。"
                return
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
