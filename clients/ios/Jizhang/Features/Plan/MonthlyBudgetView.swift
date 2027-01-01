import SwiftUI

@MainActor struct MonthlyBudgetSummary: View {
    @ObservedObject var api: APIClient
    @StateObject private var resource = LedgerResource<MonthlyBudgetSnapshot>()
    @ObservedObject private var privacy = HomePrivacyStore.shared

    var body: some View {
        NavigationLink { MonthlyBudgetView(api: api).id(api.identity) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("月度预算", systemImage: "gauge.with.dots.needle.33percent")
                    Spacer()
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }.font(.subheadline.weight(.semibold))
                if let value = resource.value, value.configured {
                    Text("剩余 " + money(value.remainingCents) + " · 每日可用 " + money(value.dailyAvailableCents))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(resource.error == nil ? "设置本月与分类开销限额" : "预算暂不可用，点此重试")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .task(id: api.ledgerRevision) { await resource.load { try await api.request("/budget/monthly") } }
    }
    private func money(_ cents: Int64) -> String { privacy.isBalanceHidden ? "••••" : LedgerFormat.money(cents) }
}

@MainActor struct MonthlyBudgetView: View {
    @ObservedObject var api: APIClient
    @StateObject private var resource = LedgerResource<MonthlyBudgetSnapshot>()
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @State private var month = MonthlyBudgetSnapshot.month()
    @State private var editing = false
    @State private var scope: String?
    @State private var dismissed = Set<String>()

    var body: some View {
        List {
            Section {
                HStack {
                    Button { month = MonthlyBudgetSnapshot.shifted(month, by: -1) } label: { Label("上月", systemImage: "chevron.left") }
                    Spacer()
                    Text(month).monospacedDigit()
                    Spacer()
                    Button { month = MonthlyBudgetSnapshot.shifted(month, by: 1) } label: { Label("下月", systemImage: "chevron.right") }
                }.buttonStyle(.borderless)
                Text("按北京时间自然月统计全部账户的原始支出，含未指定资金用途的账单。退款计入到账月收入，不回补月预算或分类限额。工资、转账和对账调整不计为预算支出。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.jizhangThemedRow()
            if let error = resource.error {
                Section { Button(error + " 点此重试；404 时请先升级服务端。") { Task { await load() } } }.jizhangThemedRow()
            }
            if resource.loading { LedgerLoadingView() }
            if let value = resource.value, value.month == month {
                Section(value.configured ? "本月限额" : "尚未设置预算") {
                    metric("预算", value.totalCents)
                    metric("已用", value.usedCents)
                    metric("剩余", value.remainingCents)
                    if let bps = value.usageBps {
                        LabeledContent("使用比例", value: privacy.isBalanceHidden ? "••••" : String(format: "%.1f%%", Double(bps) / 100))
                    }
                    LabeledContent("含今天剩余天数", value: String(value.daysRemaining))
                    metric("每日建议可用", value.dailyAvailableCents)
                    metric("按当前速度预计月支出", value.projectedCents)
                    metric("当月退款收入", value.refundIncomeCents)
                    if let days = value.daysUntilPayDay { LabeledContent("距离发薪日", value: days == 0 ? "今天" : "\(days) 天") }
                    if month == MonthlyBudgetSnapshot.month() {
                        NavigationLink {
                            BudgetSuggestionsView(api: api).id(api.identity)
                        } label: {
                            Label(BudgetSuggestionBook.title, systemImage: "sparkles")
                        }.accessibilityIdentifier("budget.suggestions")
                    }
                    Button("设置本月预算") { editing = true }.disabled(resource.loading || resource.error != nil)
                }.jizhangThemedRow()
                if value.configured {
                    Section("分类限额 · 仅限所选末级分类") {
                        if value.categories.isEmpty { Text("尚未单独设置分类限额").foregroundStyle(.secondary) }
                        ForEach(value.categories) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).font(.headline)
                                Text("已用 " + money(item.usedCents) + " / " + money(item.limitCents) + " · 剩余 " + money(item.remainingCents))
                                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }.jizhangThemedRow()
                    ForEach(value.alerts.filter { !dismissed.contains($0.id) }) { alert in
                        Section {
                            Text(privacy.isBalanceHidden ? "预算有提醒" : alert.title + (alert.threshold == 100 ? "已达到或超过限额" : "已使用至少 80%"))
                            Button("知道了") {
                                MonthlyBudgetReminders(scope: scope).dismiss(alert.id); dismissed.insert(alert.id)
                            }
                        }.jizhangThemedRow()
                    }
                }
            }
        }
        .jizhangThemedList()
        .navigationTitle("月度预算")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: month + ":" + String(api.ledgerRevision)) { await load() }
        .task {
            guard let user: AuthenticatedUser = try? await api.request("/auth/me") else { return }
            scope = HomeQuickActionsPreferences.scope(server: api.baseURL, userID: user.id)
            dismissed = MonthlyBudgetReminders(scope: scope).dismissed()
        }
        .refreshable { await load() }
        .sheet(isPresented: $editing, onDismiss: { Task { await load() } }) {
            if let snapshot = resource.value {
                NavigationStack { MonthlyBudgetEditor(api: api, snapshot: snapshot) }.id(api.identity)
            }
        }
    }
    private func money(_ cents: Int64) -> String { privacy.isBalanceHidden ? "••••" : LedgerFormat.money(cents) }
    private func metric(_ title: String, _ cents: Int64) -> some View { LabeledContent(title, value: money(cents)) }
    private func load() async {
        let selected = month
        await resource.load {
            let value: MonthlyBudgetSnapshot = try await api.request("/budget/monthly?month=" + selected)
            guard value.month == selected, value.basis == "gross-expense" else { throw APIError.invalidResponse }
            return value
        }
    }
}

@MainActor private struct MonthlyBudgetEditor: View {
    let api: APIClient
    let snapshot: MonthlyBudgetSnapshot
    @State private var total = ""
    @State private var payDay = 0
    @State private var limits: [String: String] = [:]
    @StateObject private var categories = LedgerResource<[LedgerCategory]>()
    @State private var submitted = false
    @State private var saving = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section(snapshot.month) {
                TextField("月预算（元）", text: $total).keyboardType(.decimalPad)
                Picker("可选发薪日", selection: $payDay) {
                    Text("不设置").tag(0)
                    ForEach(1...31, id: \.self) { Text("每月 \($0) 日").tag($0) }
                }
                Text("不足所选日期时按当月最后一天。各月预算独立保存，分类限额合计不超过月预算。零预算表示不安排开销。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.jizhangThemedRow()
            Section("分类限额（元，留空不设置）") {
                if categories.loading { ProgressView() }
                ForEach(categories.value ?? []) { category in
                    HStack {
                        Text(category.name)
                        Spacer()
                        TextField("未设置", text: Binding(get: { limits[category.id] ?? "" }, set: { limits[category.id] = $0 }))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityLabel(category.name + "限额，元")
                    }
                }
            }.jizhangThemedRow()
            Section {
                if let error = error ?? categories.error { Text(error).foregroundStyle(.red) }
                Button("保存预算") { Task { await save() } }
                    .disabled(submitted || categories.value == nil || categories.loading)
            }.jizhangThemedRow()
        }
        .disabled(submitted)
        .jizhangThemedList()
        .navigationTitle("设置预算")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(saving) } }
        .interactiveDismissDisabled(saving)
        .task {
            total = amount(snapshot.totalCents); payDay = snapshot.payDay ?? 0
            limits = Dictionary(uniqueKeysWithValues: snapshot.categories.map { ($0.categoryId, amount($0.limitCents)) })
            await categories.load {
                let page: LedgerPage<LedgerCategory> = try await api.request("/categories")
                return LedgerCategory.bookable(in: page.items).filter { $0.type == 0 }
            }
        }
    }
    private func amount(_ value: Int64) -> String { "\(value / 100)." + String(format: "%02lld", value % 100) }
    private func save() async {
        guard !submitted, let available = categories.value else { return }
        do {
            let totalCents = try LedgerTransactionDraft.cents(total, allowingZero: true)
            let rows = try available.compactMap { category -> JSONValue? in
                let text = (limits[category.id] ?? "").trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return nil }
                return .object(["categoryId": .string(category.id), "limitCents": .integer(try LedgerTransactionDraft.cents(text, allowingZero: true))])
            }
            let body = JSONValue.object([
                "month": .string(snapshot.month), "expectedRevision": .integer(snapshot.revision),
                "totalCents": .integer(totalCents), "categories": .array(rows),
                "payDay": payDay == 0 ? .null : .integer(Int64(payDay))
            ])
            submitted = true; saving = true
            defer { saving = false }
            let value: MonthlyBudgetSnapshot = try await api.request("/budget/monthly", method: "PUT", body: body)
            guard value.month == snapshot.month, value.revision == snapshot.revision + 1 else { throw APIError.invalidResponse }
            api.notifyLedgerChanged(); dismiss()
        } catch {
            self.error = error.localizedDescription + (submitted ? " 请关闭后刷新核对保存结果。" : "")
        }
    }
}
