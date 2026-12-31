import SwiftUI

@MainActor struct SavingsGoalSummary: View {
    @ObservedObject var api: APIClient
    @ObservedObject var resource: LedgerResource<SavingsGoalBook>
    @ObservedObject private var privacy = HomePrivacyStore.shared

    var body: some View {
        NavigationLink { SavingsGoalView(api: api).id(api.identity) } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("存钱目标", systemImage: "target")
                    Spacer()
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }.font(.subheadline.weight(.semibold))
                if let error = resource.error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                } else if let book = resource.value {
                    SavingsProgress(book: book, hidden: privacy.isBalanceHidden)
                } else {
                    Text("正在读取手动进度…").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("plan.savings")
    }
}

private struct SavingsProgress: View {
    let book: SavingsGoalBook
    let hidden: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let reserve = book.reserve {
                Text("已存 " + money(reserve.balanceCents))
                    .font(.headline.monospacedDigit()).privacySensitive()
                if let target = book.target {
                    if !hidden {
                        ProgressView(value: Double(target.progressBasisPoints), total: 10_000)
                            .accessibilityLabel("存钱进度")
                            .accessibilityValue(LedgerFormat.ratio(bps: target.progressBasisPoints))
                    }
                    Text("目标 " + money(target.targetCents) + "  ·  还差 " + money(target.gapCents))
                        .monospacedDigit().privacySensitive()
                    Text("目标日 " + target.dueDay + (hidden ? "" : "  ·  " + LedgerFormat.ratio(bps: target.progressBasisPoints)))
                        .foregroundStyle(.secondary)
                    if let reminder = target.reminderText(hidden: hidden) {
                        Label(reminder, systemImage: "bell.fill").font(.subheadline.weight(.medium))
                    }
                } else {
                    Text("沿用已确认的应急储备，可设置目标金额与期限。").foregroundStyle(.secondary)
                }
            } else {
                Text("设置目标日，手动记录每次存入和取出。").foregroundStyle(.secondary)
            }
        }.font(.footnote).fixedSize(horizontal: false, vertical: true)
    }

    private func money(_ cents: Int64) -> String { hidden ? "••••" : LedgerFormat.wrappingMoney(cents) }
}

@MainActor struct SavingsGoalView: View {
    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: SavingsGoalStore
    @State private var editing: SavingsGoalDraft?
    @Environment(\.scenePhase) private var phase

    init(api: APIClient) {
        self.api = api
        _store = StateObject(wrappedValue: SavingsGoalStore(api: api))
    }

    var body: some View {
        List {
            if store.busy { LedgerLoadingView(title: "正在核对存钱进度…") }
            if let notice = store.notice {
                Section {
                    Text(notice)
                    Button(store.pending == nil ? "重新读取" : "核对回执") { Task { await store.load() } }
                    if store.canRetry {
                        Button("用原编号重试") { Task { await store.load(retry: true) } }
                    }
                }.disabled(store.busy).jizhangThemedRow()
            }
            if let book = store.book {
                overview(book)
                if let reserve = book.reserve {
                    Section("手动确认 · 应急储备") {
                        Text("期初 " + money(reserve.openingCents) + " · " + LedgerFormat.date(reserve.openingAt, time: true))
                        Text("累计存入 " + money(reserve.depositCents))
                        Text("累计取出 " + money(reserve.withdrawalCents))
                        Button("更正期初") { editing = SavingsGoalDraft(book: book, action: .opening) }
                            .disabled(!store.writable)
                    }.jizhangThemedRow()
                    SavingsHistorySection(api: api, book: book, hidden: privacy.isBalanceHidden, writable: store.writable,
                                          editing: $editing, refresh: { await store.load() })
                        .id(book.state.revision)
                }
            }
        }
        .jizhangThemedList()
        .navigationTitle("存钱目标")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: api.ledgerRevision) { await store.load() }
        .refreshable { await store.load() }
        .onChange(of: phase) { _, value in
            if value == .active && editing == nil { Task { await store.load() } }
        }
        .sheet(item: $editing) { draft in
            SavingsGoalEditor(store: store, draft: draft)
        }
    }

    private func overview(_ book: SavingsGoalBook) -> some View {
        Section {
            SavingsProgress(book: book, hidden: privacy.isBalanceHidden)
            if let target = book.target {
                let label = target.reminderDays.map { $0 == 0 ? "目标日当天" : "提前 \($0) 天" } ?? "已关闭"
                LabeledContent("站内提醒", value: label)
            }
            Button(book.target == nil ? "设置存钱目标" : "调整目标与提醒") {
                editing = SavingsGoalDraft(book: book, action: .target)
            }.disabled(!store.writable)
            if book.reserve != nil {
                Button { editing = SavingsGoalDraft(book: book, action: .add) } label: {
                    Label("记录存入", systemImage: "plus.circle")
                }.disabled(!store.writable)
                Button { editing = SavingsGoalDraft(book: book, action: .add, kind: .withdrawal) } label: {
                    Label("记录取出", systemImage: "minus.circle")
                }.disabled(!store.writable)
            }
        } footer: {
            Text("已存金额来自手动确认的应急储备。记录进度不会转账，也不会改变账户余额、收支或四用途资金。")
        }.jizhangThemedRow()
    }

    private func money(_ cents: Int64) -> String { privacy.isBalanceHidden ? "••••" : LedgerFormat.wrappingMoney(cents) }
}

@MainActor private struct SavingsHistorySection: View {
    let api: APIClient
    let book: SavingsGoalBook
    let hidden, writable: Bool
    @Binding var editing: SavingsGoalDraft?
    let refresh: @MainActor () async -> Void
    @State private var history = SavingsGoalHistory()
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        Section("进度记录") {
            ForEach(history.entries) { entry in
                Button {
                    editing = SavingsGoalDraft(book: book, action: .change, entry: entry)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.kind.title + " " + (hidden ? "••••" : LedgerFormat.wrappingMoney(entry.amountCents)))
                            .font(.headline.monospacedDigit()).foregroundStyle(.primary)
                        Text(LedgerFormat.date(entry.date, time: true) + " · 更正或删除")
                            .font(.footnote).foregroundStyle(.secondary)
                        if !hidden && !entry.note.isEmpty { Text(entry.note).font(.subheadline).foregroundStyle(.primary) }
                    }.frame(maxWidth: .infinity, alignment: .leading).privacySensitive()
                }.disabled(!writable || failed)
            }
            if failed {
                Text("记录可能已变动，重新读取后再核对。").foregroundStyle(.secondary)
                Button("刷新进度与记录") { Task { await refresh(); await load(reset: true) } }.disabled(loading)
            } else if loading {
                ProgressView()
            } else if history.cursor != nil {
                Button("查看更多记录") { Task { await load(reset: false) } }
            } else if history.entries.isEmpty {
                Text("还没有存入或取出记录。").foregroundStyle(.secondary)
            }
        }.jizhangThemedRow().task { await load(reset: true) }
    }

    private func load(reset: Bool) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            var next = reset ? SavingsGoalHistory() : history
            let page: SavingsGoalHistory.Page = try await api.request(next.path, expectedStatus: 200)
            guard !Task.isCancelled else { return }
            try next.append(page, book: book)
            history = next
            failed = false
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

@MainActor private struct SavingsGoalEditor: View {
    @ObservedObject var store: SavingsGoalStore
    @State var draft: SavingsGoalDraft
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var reveal = false
    @State private var error: String?
    @State private var review: SavingsGoalWrite?

    private var concealed: Bool { privacy.isBalanceHidden && !reveal }
    private var changed: Bool { store.book?.state.revision != draft.book.state.revision }
    private var canSave: Bool { !concealed && store.writable && !changed }

    var body: some View {
        NavigationStack {
            Form {
                if concealed {
                    Section {
                        Text("金额已隐藏。继续后只在本次编辑中显示金额与备注。")
                        Button("在本次编辑中显示") { reveal = true }
                    }.jizhangThemedRow()
                } else {
                    fields
                }
                if let error { Text(error).jizhangThemedRow() }
                if changed { Text("进度有变化，请返回后重新核对。").jizhangThemedRow() }
                if let notice = store.notice { Text(notice).jizhangThemedRow() }
            }
            .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .disabled(store.busy)
            .navigationTitle(draft.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(store.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("核对") { prepare(draft) }.disabled(!canSave)
                }
            }
            .alert(review?.action == .remove ? "删除这条进度记录？" : "确认保存？", isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }
            ), presenting: review) { write in
                Button(write.action == .remove ? "删除记录" : "保存进度", role: write.action == .remove ? .destructive : nil) {
                    Task {
                        guard canSave else { return }
                        await store.confirm(write)
                        dismiss()
                    }
                }
                Button("返回修改", role: .cancel) {}
            } message: { write in
                Text(confirmation(write))
            }
            .interactiveDismissDisabled(store.busy)
        }
    }

    @ViewBuilder private var fields: some View {
        if draft.action == .target {
            Section("目标与期限") {
                amountField("目标金额（元）", text: $draft.amount)
                DatePicker("目标日", selection: $draft.due, displayedComponents: .date)
            }.jizhangThemedRow()
            Section {
                Toggle("站内提醒", isOn: $draft.reminders)
                if draft.reminders {
                    Stepper(draft.lead == 0 ? "目标日当天" : "提前 \(draft.lead) 天", value: $draft.lead, in: 0...30)
                }
            } footer: {
                Text("按北京时间，在计划页提醒临近目标日、到期、超期和达标。关闭后仍可查看进度。")
            }.jizhangThemedRow()
        }
        if draft.action == .opening || (draft.action == .target && draft.book.reserve == nil) {
            Section {
                amountField("期初已存（元）", text: $draft.opening)
                DatePicker("期初时间", selection: $draft.date, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
            } footer: {
                Text("请填写开始记录时已有的应急储备，没有可填 0。期初之前不能补记存取。")
            }.jizhangThemedRow()
        }
        if draft.action == .add || draft.action == .change {
            Section {
                Picker("方向", selection: $draft.kind) {
                    Text("存入").tag(SavingsGoalEntry.Kind.deposit)
                    Text("取出").tag(SavingsGoalEntry.Kind.withdrawal)
                }.pickerStyle(.segmented)
                amountField("金额（元）", text: $draft.amount)
                DatePicker("记录时间", selection: $draft.date, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                TextField("备注（选填）", text: $draft.note, axis: .vertical)
            } footer: {
                Text("手动记录进度，账户余额不变。每次取出都不能超过当时已存金额。")
            }.jizhangThemedRow()
            if draft.entry != nil {
                Button("删除这条进度记录", role: .destructive) {
                    prepare(SavingsGoalDraft(book: draft.book, action: .remove, entry: draft.entry))
                }.disabled(!canSave).jizhangThemedRow()
            }
        }
    }

    private func amountField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            TextField(title, text: text).keyboardType(.decimalPad).monospacedDigit()
        }
    }

    private func prepare(_ value: SavingsGoalDraft) {
        do { review = try value.write(); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func confirmation(_ write: SavingsGoalWrite) -> String {
        var parts = [String]()
        let body = write.body
        if let target = body["targetCents"].intValue {
            parts.append("目标 " + LedgerFormat.money(target) + " · " + (body["dueDay"].stringValue ?? ""))
        }
        if let opening = body["openingCents"].intValue { parts.append("期初 " + LedgerFormat.money(opening)) }
        if let amount = body["amountCents"].intValue { parts.append(draft.kind.title + " " + LedgerFormat.money(amount)) }
        if write.action == .remove, let entry = draft.entry {
            parts.append(entry.kind.title + " " + LedgerFormat.money(entry.amountCents) + " · " + LedgerFormat.date(entry.date, time: true))
        }
        parts.append("只更新手动进度，不改变账户余额。")
        return parts.joined(separator: "\n")
    }
}
