import SwiftUI

struct LedgerRecurringDraft: Identifiable {
    let id = UUID()
    var ruleID: String?
    var name = ""
    var type = LedgerBillKind.expense
    var amount = ""
    var categoryID = ""
    var accountID = ""
    var frequency = LedgerRecurringRule.Frequency.monthly
    var anchor = Date()

    init(rule: LedgerRecurringRule? = nil) {
        guard let rule else { return }
        ruleID = rule.id; name = rule.name; type = rule.type
        amount = "\(rule.amountCents / 100)." + String(format: "%02lld", rule.amountCents % 100)
        categoryID = rule.categoryId; accountID = rule.accountId; frequency = rule.frequency
        anchor = Date(timeIntervalSince1970: Double(rule.anchorDate) / 1000)
    }

    func body(categories: [LedgerCategory], accounts: [LedgerAccount]) throws -> JSONValue {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= 60 else { throw RecurringInputError.name }
        guard LedgerCategory.bookable(in: categories).contains(where: { $0.id == categoryID && $0.type == type.rawValue }) else {
            throw LedgerBillEditError.missingCategory
        }
        guard accounts.contains(where: { $0.id == accountID && $0.disabled != true }) else {
            throw LedgerBillEditError.missingAccount
        }
        return .object([
            "name": .string(trimmed), "type": .integer(Int64(type.rawValue)),
            "amountCents": .integer(try LedgerAmountExpression.cents(amount)),
            "categoryId": .string(categoryID), "accountId": .string(accountID),
            "frequency": .string(frequency.rawValue),
            "anchorDate": .integer(Int64(anchor.timeIntervalSince1970 * 1000))
        ])
    }
}

private enum RecurringInputError: LocalizedError {
    case name
    var errorDescription: String? { "请填写规则名称，最多 60 个字符。" }
}

private struct RecurringPage {
    let rules: [LedgerRecurringRule]
    let occurrences: [LedgerPendingOccurrence]
    let metadata: LedgerMetadata
}

@MainActor struct LedgerRecurringView: View {
    @ObservedObject var api: APIClient
    @StateObject private var resource = LedgerResource<RecurringPage>()
    @State private var draft: LedgerRecurringDraft?
    @State private var busy = false
    @State private var error: String?
    @State private var deleting: LedgerRecurringRule?
    @State private var confirming: LedgerPendingOccurrence?
    @State private var showHistory = false

    var body: some View {
        List {
            Section {
                Text("规则仅生成待确认项，不影响余额。支出若已导入或手动记录，请到「计划 → 固定支出与订阅」关联已有账单。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("生成到期待确认项") { Task { await mutate("/recurring/generate") } }
                    .disabled(busy || resource.loading || resource.value == nil)
            }.jizhangThemedRow()
            if let error = error ?? resource.error {
                Section { Text(error).foregroundStyle(.red) }.jizhangThemedRow()
            }
            if resource.loading { LedgerLoadingView() }
            if let page = resource.value {
                Section("待确认") {
                    let pending = page.occurrences.filter { $0.status == .pending }
                    if pending.isEmpty { Text("没有待确认账单").foregroundStyle(.secondary) }
                    ForEach(pending) { item in occurrenceRow(item, page: page) }
                }.jizhangThemedRow()
                Section("周期规则") {
                    if page.rules.isEmpty { Text("点右上角加号添加规则").foregroundStyle(.secondary) }
                    ForEach(page.rules) { rule in ruleRow(rule, page: page) }
                }.jizhangThemedRow()
                Section {
                    DisclosureGroup("已处理记录", isExpanded: $showHistory) {
                        ForEach(page.occurrences.filter { $0.status != .pending }) { item in
                            occurrenceRow(item, page: page)
                        }
                    }
                }.jizhangThemedRow()
            }
        }
        .jizhangThemedList()
        .navigationTitle("周期账单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { draft = LedgerRecurringDraft() } label: { Label("新增规则", systemImage: "plus") }
                    .disabled(busy)
            }
        }
        .sheet(item: $draft, onDismiss: { Task { await load() } }) { value in
            NavigationStack { LedgerRecurringEditor(api: api, draft: value) }.id(api.identity)
        }
        .confirmationDialog("删除此规则及其待确认项？已入账和已忽略的历史保留。",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let rule = deleting {
                Button("删除规则", role: .destructive) { Task { await mutate("/recurring/rules/" + rule.id, method: "DELETE") } }
            }
        }
        .confirmationDialog("确认后将按所示金额、日期、分类和账户新增账单。已入账时请勿重复确认。",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
            if let item = confirming {
                Button("确认入账 " + LedgerFormat.money(item.amountCents)) {
                    Task { await mutate("/recurring/occurrences/" + item.id + "/confirm") }
                }
            }
        }
        .task(id: api.ledgerRevision) { await load() }
        .refreshable { await load() }
    }

    private func ruleRow(_ rule: LedgerRecurringRule, page: RecurringPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { draft = LedgerRecurringDraft(rule: rule) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(rule.name).font(.headline)
                    Text(rule.frequency.title + " · " + rule.type.title + " " + LedgerFormat.money(rule.amountCents))
                    Text(page.metadata.accountName(rule.accountId) + " · " + page.metadata.categoryName(rule.categoryId))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(rule.enabled ? "下次到期 " + LedgerFormat.date(rule.nextDueDate) : "已暂停")
                        .font(.caption).foregroundStyle(.secondary)
                    if rule.hasOlderDue { Text("更早到期记录待核对").font(.caption) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).disabled(busy)
            HStack {
                Button(rule.enabled ? "暂停" : "恢复") {
                    Task { await mutate("/recurring/rules/" + rule.id + "/enabled", body: .object(["enabled": .bool(!rule.enabled)])) }
                }
                Spacer()
                Button("删除", role: .destructive) { deleting = rule }
            }.buttonStyle(.borderless).disabled(busy)
            if !rule.enabled { Text("恢复后从下一次到期继续，暂停期间不补生成。").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 4)
    }

    private func occurrenceRow(_ item: LedgerPendingOccurrence, page: RecurringPage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.note.isEmpty ? "周期账单" : item.note).font(.headline)
            Text(item.type.title + " " + LedgerFormat.money(item.amountCents) + " · " + LedgerFormat.date(item.plannedDate))
            Text(page.metadata.categoryName(item.categoryId) + " · " + page.metadata.accountName(item.accountId))
                .font(.caption).foregroundStyle(.secondary)
            if item.status == .pending {
                HStack {
                    Button("核对并入账") { confirming = item }
                    Spacer()
                    Button("忽略本次") { Task { await mutate("/recurring/occurrences/" + item.id + "/ignore") } }
                }.buttonStyle(.borderless).disabled(busy)
            } else {
                Text(item.status == .confirmed ? "已入账" : "已忽略").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }

    private func load() async {
        await resource.load {
            async let rules: LedgerPage<LedgerRecurringRule> = api.request("/recurring/rules")
            async let occurrences: LedgerPage<LedgerPendingOccurrence> = api.request("/recurring/occurrences")
            async let metadata = LedgerMetadata.load(api: api)
            return try await RecurringPage(rules: rules.items, occurrences: occurrences.items, metadata: metadata)
        }
    }

    private func mutate(_ path: String, method: String = "POST", body: JSONValue? = nil) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let _: JSONValue = try await api.request(path, method: method, body: body)
            api.notifyLedgerChanged()
        } catch {
            self.error = error.localizedDescription + " 请刷新核对结果；同一待确认项重试不会重复入账。"
        }
        await load()
    }
}

@MainActor private struct LedgerRecurringEditor: View {
    let api: APIClient
    @State var draft: LedgerRecurringDraft
    @StateObject private var options = LedgerResource<LedgerMetadata>()
    @State private var saving = false
    @State private var submitted = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField("名称", text: $draft.name)
                Picker("收支", selection: $draft.type) {
                    ForEach(LedgerBillKind.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }.onChange(of: draft.type) { _, _ in draft.categoryID = "" }
                TextField("金额", text: $draft.amount).keyboardType(.decimalPad)
                if let data = options.value {
                    Picker("分类", selection: $draft.categoryID) {
                        Text("请选择").tag("")
                        ForEach(LedgerCategory.bookable(in: data.categories).filter { $0.type == draft.type.rawValue }) {
                            Text($0.name).tag($0.id)
                        }
                    }
                    Picker("账户", selection: $draft.accountID) {
                        Text("请选择").tag("")
                        ForEach(data.accounts.filter { $0.disabled != true }) { Text($0.name).tag($0.id) }
                    }
                }
                Picker("频率", selection: $draft.frequency) {
                    ForEach(LedgerRecurringRule.Frequency.allCases, id: \.rawValue) { Text($0.title).tag($0) }
                }
                DatePicker("起始日期", selection: $draft.anchor, in: ...Date(), displayedComponents: .date)
            }.disabled(submitted).jizhangThemedRow()
            Section {
                Text("起始日期决定每期日期。月末不足天数时取当月最后一天。生成后仍需逐笔确认。修改规则不改变已生成的待确认项。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let error = error ?? options.error { Text(error).foregroundStyle(.red) }
                if options.loading { ProgressView() }
                Button("保存规则") { Task { await save() } }
                    .disabled(submitted || options.value == nil || options.loading)
            }.jizhangThemedRow()
        }
        .jizhangThemedList()
        .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
        .navigationTitle(draft.ruleID == nil ? "新增周期规则" : "编辑周期规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(saving) } }
        .interactiveDismissDisabled(saving)
        .task {
            await options.load {
                async let categories: LedgerPage<LedgerCategory> = api.request("/categories")
                async let accounts: LedgerPage<LedgerAccount> = api.request("/accounts")
                return try await LedgerMetadata(categories: categories.items, accounts: accounts.items)
            }
        }
    }

    private func save() async {
        guard !submitted, let options = options.value else { return }
        let body: JSONValue
        do { body = try draft.body(categories: options.categories, accounts: options.accounts) }
        catch { self.error = error.localizedDescription; return }
        submitted = true; saving = true; error = nil
        defer { saving = false }
        do {
            let path = draft.ruleID.map { "/recurring/rules/" + $0 } ?? "/recurring/rules"
            let _: LedgerRecurringRule = try await api.request(path, method: draft.ruleID == nil ? "POST" : "PATCH", body: body)
            api.notifyLedgerChanged(); dismiss()
        } catch {
            self.error = error.localizedDescription + " 保存结果需要核对，请关闭后刷新规则列表。"
        }
    }
}
