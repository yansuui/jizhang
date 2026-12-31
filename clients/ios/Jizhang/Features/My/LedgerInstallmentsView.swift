import SwiftUI

private struct InstallmentTarget: Identifiable {
    let id = UUID()
    let action: LedgerInstallmentDraft.Action
    let book: LedgerInstallmentBook
    let plan: LedgerInstallment?
}

@MainActor struct LedgerInstallmentsView: View {
    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: LedgerInstallmentStore
    @State private var editing: InstallmentTarget?
    @State private var repayment: LedgerCardRepayment?
    @State private var bill: LedgerBillSelection?
    @Environment(\.scenePhase) private var phase
    private let accountID: String?

    init(api: APIClient, accountID: String? = nil) {
        self.api = api
        self.accountID = accountID
        _store = StateObject(wrappedValue: LedgerInstallmentStore(api: api))
    }

    private var hidden: Bool { privacy.isBalanceHidden }
    private func money(_ amount: Int64) -> String { hidden ? "••••" : LedgerFormat.wrappingMoney(amount) }

    var body: some View {
        List {
            if store.busy { LedgerLoadingView(title: "正在核对分期…") }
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
                let plans = book.items.filter { accountID == nil || accountID == $0.accountId }
                Section {
                    Button {
                        editing = InstallmentTarget(action: .create, book: book, plan: nil)
                    } label: {
                        Label("从信用卡消费新建分期", systemImage: "plus.circle.fill")
                    }.disabled(!store.writable || hidden)
                } footer: {
                    Text(hidden ? "金额已隐藏。请先在首页显示金额再核对分期。" :
                        "先在信用卡详情设置账单日和还款日。消费当天记一次支出，分期只改变出账时间。还款后请用转入本卡的记录核对，避免重复转账。")
                }.jizhangThemedRow()
                if plans.isEmpty { LedgerEmptyView(title: "暂无分期计划", symbol: "calendar") }
                group("待核对", plans.filter { $0.next != nil }, book)
                group("已完成", plans.filter { $0.next == nil }, book)
            }
        }
        .jizhangThemedList()
        .navigationTitle("分期付款")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: api.ledgerRevision) { await store.load() }
        .refreshable { await store.load() }
        .onChange(of: phase) { _, value in
            if value == .active && editing == nil && repayment == nil { Task { await store.load() } }
        }
        .sheet(item: $editing) { target in
            InstallmentEditor(api: api, accountID: accountID, store: store, target: target)
        }
        .sheet(item: $bill) { item in LedgerLinkedBillDetail(api: api, id: item.id) }
        .sheet(item: $repayment) { item in
            if let transfers = api.offlineBills?.transfers {
                LedgerTransferEditor(api: api, mutation: transfers, repayment: item) { repayment = nil }
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ plans: [LedgerInstallment], _ book: LedgerInstallmentBook) -> some View {
        if !plans.isEmpty {
            Section(title) {
                ForEach(plans) { plan in
                    DisclosureGroup {
                        details(plan, book)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(plan.accountName + " · " + LedgerFormat.date(plan.date)).font(.headline)
                            if !hidden && !plan.note.isEmpty { Text(plan.note).lineLimit(2).privacySensitive() }
                            Text(plan.status.title + " · 共 \(plan.periods) 期").font(.subheadline)
                            if let next = plan.next {
                                Text("第 \(next.number) 期 · \(next.dueDate) 到期").font(.footnote)
                                metric("本期预计待还", next.dueCents)
                            } else {
                                metric("原本金", plan.principalCents)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }.jizhangThemedRow()
        }
    }

    @ViewBuilder private func details(_ plan: LedgerInstallment, _ book: LedgerInstallmentBook) -> some View {
        metric("消费本金", plan.principalCents)
        metric("已核对本金", plan.paidCents)
        metric("已记分期费用", plan.paidFeeCents)
        if plan.returnedCents > 0 { metric("退款抵扣本金", plan.returnedCents) }
        if plan.excludedRefund {
            Text("有退款未计入。仅抵扣已到账本卡且能确定属于本单的金额。").font(.footnote)
        }
        metric("剩余本金", plan.remainingCents)
        metric("预计剩余费用", plan.remainingFeeCents)
        metric("预计合计待还", plan.dueCents)
        if !hidden {
            Button("查看原消费或记录退款") { bill = LedgerBillSelection(id: plan.purchaseId) }
            if plan.disabled {
                Text("信用卡已停用，重新启用后可核对还款。").font(.footnote)
            } else if plan.next != nil {
                actions(plan, book)
            }
        }
        DisclosureGroup("分期表") {
            ForEach(plan.installments) { row in
                VStack(alignment: .leading, spacing: 5) {
                    Text("第 \(row.number) 期 · " + row.status.title).font(.subheadline.weight(.semibold))
                    Text(row.statementDate + " 出账 · " + row.dueDate + " 到期").font(.footnote)
                    metric("本金", row.principalCents)
                    metric("原预计费用", row.feeCents)
                    if row.returnedCents > 0 { metric("退款抵扣", row.returnedCents) }
                    metric("预计待还", row.dueCents)
                }.padding(.vertical, 4)
            }
        }
        if !plan.payments.isEmpty {
            DisclosureGroup("已核对还款") {
                ForEach(plan.payments) { match in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(match.fromAccountName + " 转入 · " + LedgerFormat.date(match.date, time: true)).font(.footnote)
                        metric("本金", match.principalCents)
                        metric("新增费用", match.feeCents)
                        if !hidden, let fee = match.feeTransactionId {
                            Button("查看费用账单") { bill = LedgerBillSelection(id: fee) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        if !hidden {
            Button("取消分期", role: .destructive) {
                editing = InstallmentTarget(action: .cancel, book: book, plan: plan)
            }.disabled(!store.writable)
        }
    }

    @ViewBuilder private func actions(_ plan: LedgerInstallment, _ book: LedgerInstallmentBook) -> some View {
        Button("核对本期还款") { editing = InstallmentTarget(action: .pay, book: book, plan: plan) }
            .disabled(!store.writable)
        Button("提前结清") { editing = InstallmentTarget(action: .settle, book: book, plan: plan) }
            .disabled(!store.writable)
        Button("尚未记过还款？记录一笔转账") { repayment = LedgerCardRepayment(api: api, installment: plan) }
            .disabled(!store.writable)
        Text("仅核对已发生的还款。转账入账后再选它核对，本页进度与银行账单可能不同。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func metric(_ label: String, _ cents: Int64) -> some View {
        LabeledContent(label, value: money(cents)).monospacedDigit().privacySensitive()
    }
}

@MainActor private struct InstallmentEditor: View {
    let api: APIClient
    let accountID: String?
    @ObservedObject var store: LedgerInstallmentStore
    let target: InstallmentTarget
    @State private var draft: LedgerInstallmentDraft
    @State private var review: LedgerInstallmentWrite?
    @State private var options: [InstallmentSource] = []
    @State private var loading = false
    @State private var hasMore = true
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(api: APIClient, accountID: String?, store: LedgerInstallmentStore, target: InstallmentTarget) {
        self.api = api
        self.accountID = accountID
        self.store = store
        self.target = target
        _draft = State(initialValue: LedgerInstallmentDraft(action: target.action))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let plan = target.plan {
                    Section {
                        Text(plan.accountName + " · " + LedgerFormat.date(plan.date, time: true))
                        LabeledContent("原本金", value: LedgerFormat.wrappingMoney(plan.principalCents))
                        if target.action == .cancel {
                            Text("将恢复原消费的正常出账时间，解除所有分期关联。已记的消费、转账、费用和退款都会保留。")
                        } else if let next = plan.next {
                            let amount = target.action == .settle ? plan.remainingCents : next.remainingCents
                            LabeledContent("本次本金", value: LedgerFormat.wrappingMoney(amount))
                            if target.action == .pay {
                                LabeledContent("本期预计费用", value: LedgerFormat.wrappingMoney(next.feeCents))
                            }
                        }
                    }.jizhangThemedRow()
                }
                if target.action != .cancel {
                    sourceSection
                    feeSection
                }
                if let error { Text(error).jizhangThemedRow() }
            }
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .disabled(!store.writable)
            .navigationTitle(target.action.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }.disabled(store.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("核对") {
                        do { review = try draft.write(book: target.book, plan: target.plan) }
                        catch { self.error = error.localizedDescription }
                    }.disabled(!store.writable || loading)
                }
            }
            .alert("确认" + target.action.title + "？", isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }
            ), presenting: review) { write in
                Button("确认", role: target.action == .cancel ? .destructive : nil) {
                    Task { await store.confirm(write); dismiss() }
                }
                Button("返回修改", role: .cancel) {}
            } message: { write in Text(summary(write)) }
            .interactiveDismissDisabled(store.busy)
            .task { if target.action != .cancel && options.isEmpty { await loadMore() } }
        }
    }

    private var sourceSection: some View {
        Section {
            if let selected = draft.source {
                sourceLabel(selected)
                Button("重新选择") { draft.source = nil }
            } else {
                ForEach(options.filter { accountID == nil || $0.accountId == accountID }) { row in
                    Button { draft.source = row } label: { sourceLabel(row) }
                }
                if loading { ProgressView() }
                else if hasMore { Button("读取更多") { Task { await loadMore() } } }
                else if !options.contains(where: { accountID == nil || $0.accountId == accountID }) {
                    Text(target.plan == nil ? "暂无可选消费，请先设置信用卡账期并记录消费。" :
                        "暂无可用转账。请先记录实际还款，已记录的请检查到账时间和可用金额。")
                }
            }
        } header: {
            Text(target.plan == nil ? "选择已入账的消费" : "选择转入本卡的还款")
        }.jizhangThemedRow()
    }

    private func sourceLabel(_ row: InstallmentSource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.originName + (target.plan == nil ? " · " : " → ") + row.accountName).font(.subheadline)
            Text(LedgerFormat.date(row.date, time: true)).font(.footnote)
            if !row.note.isEmpty { Text(row.note).lineLimit(2).font(.footnote) }
            Text((target.plan == nil ? "消费 " : "转账可用 ") + LedgerFormat.wrappingMoney(row.availableCents))
                .monospacedDigit()
        }.privacySensitive()
    }

    private var feeSection: some View {
        Section {
            if target.plan == nil { Stepper("共 \(draft.periods) 期", value: $draft.periods, in: 2...60) }
            TextField(target.plan == nil ? "预计总费用（元，可空）" : "本次新增费用（元，可空）", text: $draft.fee)
                .keyboardType(.decimalPad).privacySensitive()
            if !draft.fee.isEmpty && target.plan != nil {
                Picker("费用分类", selection: $draft.categoryID) {
                    Text("请选择").tag("")
                    ForEach(target.book.categories) { category in Text(category.name).tag(category.id) }
                }
            }
        } footer: {
            Text(target.plan == nil ? "从消费所在账期开始。按分均摊，余数从末期起每期加 1 分。预计费用不入账。" :
                "只填写本次实际收取且未入账的费用，按转账时间记为本卡支出。已记过或已减免请留空。不会新增转账。")
        }.jizhangThemedRow()
    }

    private func summary(_ write: LedgerInstallmentWrite) -> String {
        if target.action == .cancel { return "解除计划及还款关联，保留全部实账。此操作不能撤销。" }
        let cost = LedgerFormat.money(write.body["feeCents"].intValue ?? 0)
        if let principal = write.body["principalCents"].intValue {
            return "用所选转账核对本金 " + LedgerFormat.money(principal) + "，新增费用支出 " + cost + "。"
        }
        let amount = LedgerFormat.money(write.body["source"]["amountCents"].intValue ?? 0)
        return "本金 " + amount + "，共 \(draft.periods) 期，预计总费用 " + cost + "。不新增支出。"
    }

    private func loadMore() async {
        guard !loading, hasMore else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await InstallmentOptions.load(api: api, user: target.book.userId,
                                                         plan: target.plan, offset: options.count)
            guard !Task.isCancelled, api.offlineBills?.current(api) == true else { return }
            let seen = Set(options.map(\.id))
            guard !page.items.contains(where: { seen.contains($0.id) }) else { throw LedgerDataError.changedPage }
            options += page.items
            hasMore = page.hasMore
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
