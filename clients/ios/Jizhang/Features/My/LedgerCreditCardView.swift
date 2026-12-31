import SwiftUI

/// No amounts in the account-list reminders, including their accessibility labels.
@MainActor struct LedgerCardReminders: View {
    let cards: LedgerCreditCards
    let open: (String) -> Void

    var body: some View {
        ForEach(cards.items) { card in
            if let summary = card.summary, summary.reminder != nil, let item = summary.oldestUnpaid {
                Button {
                    open(card.id)
                } label: {
                    LedgerCard {
                        Label(card.name + " · " + item.status, systemImage: "bell.fill")
                            .font(.headline)
                        Text("信用卡还款日 " + item.dueDate + " · 查看账单")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
        }
    }
}

@MainActor struct LedgerCreditCardView: View {
    @ObservedObject var api: APIClient
    let accountID: String
    @EnvironmentObject private var transfers: LedgerTransferMutation
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var resource = LedgerResource<LedgerCreditCards>()
    @State private var editing: LedgerCreditCard?
    @State private var repayment: LedgerCardRepayment?

    private var stale: Bool { resource.loading || resource.error != nil }

    var body: some View {
        List {
            if resource.loading { LedgerLoadingView(title: "正在读取信用卡账单…") }
            if let error = resource.error {
                LedgerErrorView(message: error, showingPrevious: resource.value != nil) { Task { await load() } }
            }
            if let data = resource.value, let card = data.items.first {
                content(card, calculatedAt: data.calculatedAt)
            }
        }
        .jizhangThemedList()
        .navigationTitle("信用卡账单")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: api.ledgerRevision) { await load() }
        .refreshable { await load() }
        .onChange(of: phase) { _, next in
            if next == .active { Task { await load() } }
        }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { card in
            LedgerCardSettingsView(api: api, card: card)
        }
        .sheet(item: $repayment) { target in
            LedgerTransferEditor(api: api, mutation: transfers, repayment: target) { repayment = nil }
        }
    }

    private func load() async {
        await resource.load { try await LedgerCreditCards.load(api: api, accountID: accountID) }
    }

    @ViewBuilder private func content(_ card: LedgerCreditCard, calculatedAt: Int64) -> some View {
        Section {
            Text(card.name).font(.headline)
            if let settings = card.settings {
                Text("每月 \(settings.statementDay) 日出账 · \(settings.dueDay) 日还款")
                if let summary = card.summary {
                    Text("下次出账 \(summary.nextStatementDate) · 还款日 \(summary.nextDueDate)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !card.disabled { Text(reminderTitle(settings.reminderDays)).font(.footnote) }
            } else if !card.disabled {
                Text("先按银行账单设置日期，再查看每期待还金额。").foregroundStyle(.secondary)
            }
            if card.disabled {
                Text("账户已停用。保留历史账单，暂停提醒和还款录入。").font(.footnote)
            } else {
                Button(card.settings == nil ? "设置账单日和还款日" : "修改账期和提醒") { editing = card }
                    .disabled(stale)
            }
        }.jizhangThemedRow()
        if let summary = card.summary {
            Section {
                if let first = summary.oldestUnpaid {
                    Label(first.status + " · " + first.dueDate, systemImage: summary.reminder == nil ? "calendar" : "bell.fill")
                        .font(.headline)
                }
                metric("已出账待还", summary.dueCents)
                if summary.overdueCents > 0 { metric("其中已逾期", summary.overdueCents) }
                metric("未出账", summary.unbilledCents)
                if summary.openingDueCents > 0 {
                    metric("期初欠款待核对", summary.openingDueCents)
                    Text("期初欠款缺少账期，优先冲抵，未计入逾期。请对照银行账单确认还款日。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if summary.creditCents > 0 { metric("溢缴款", summary.creditCents) }
                if summary.futureCount > 0 {
                    metric("未来记录净额", summary.futureNetCents)
                    Text("未来记录已计入账面余额，生效前不抵扣待还或计入未出账。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                metric("账面余额", summary.balanceCents)
                if !card.disabled {
                    Button { repayment = LedgerCardRepayment(api: api, card: card) } label: {
                        Label("记录还款", systemImage: "arrow.right.arrow.left")
                    }.disabled(stale || transfers.locked)
                    if transfers.locked {
                        NavigationLink("前往转账核对待办") { LedgerTransfersView(api: api) }
                    }
                }
                NavigationLink("分期付款") {
                    LedgerInstallmentsView(api: api, accountID: card.id).id(api.identity)
                }
                NavigationLink("核对本卡收支和转账") {
                    LedgerEntriesView(api: api, bills: LedgerBillQuery(accountId: card.id)).id(api.identity)
                }
            } header: {
                Text("截至 " + LedgerFormat.date(calculatedAt, time: true) + " · 北京时间")
            } footer: {
                Text("账单按当前设置和账本重算，实际金额及日期请以银行为准。转入、退款和其他入账先冲抵最早欠款，再抵扣未出账。消费只记一次支出。")
            }.jizhangThemedRow()

            if summary.statements.isEmpty {
                Section("已出账") { Text("还没有产生应还金额的账期。") }.jizhangThemedRow()
            } else {
                ForEach(summary.statements) { item in
                    statement(item)
                }
            }
        }
    }

    private func statement(_ item: LedgerCardStatement) -> some View {
        Section {
            Text(item.status + " · 还款日 " + item.dueDate).font(.subheadline.weight(.semibold))
            metric("出账金额", item.billedCents)
            metric("转账已还", item.paidCents)
            metric("退款抵扣", item.refundCents)
            if item.otherCreditCents > 0 { metric("其他入账抵扣", item.otherCreditCents) }
            metric("本期待还", item.remainingCents)
        } header: {
            Text(item.statementDate + " 出账")
        }.jizhangThemedRow()
    }

    private func metric(_ title: String, _ cents: Int64) -> some View {
        LabeledContent(title, value: privacy.isBalanceHidden ? "••••" : LedgerFormat.wrappingMoney(cents))
            .monospacedDigit().privacySensitive()
    }

    private func reminderTitle(_ days: Int?) -> String {
        guard let days else { return "还款提醒已关闭" }
        return days == 0 ? "还款日当天起提醒" : "还款日前 \(days) 天起提醒"
    }
}

@MainActor private struct LedgerCardSettingsView: View {
    let api: APIClient
    @StateObject private var store: LedgerCardSettingsStore
    @Environment(\.dismiss) private var dismiss

    init(api: APIClient, card: LedgerCreditCard) {
        self.api = api
        _store = StateObject(wrappedValue: LedgerCardSettingsStore(api: api, card: card))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("账单日", selection: $store.draft.statementDay) {
                        ForEach(1...31, id: \.self) { Text("每月 \($0) 日").tag($0) }
                    }
                    Picker("还款日", selection: $store.draft.dueDay) {
                        ForEach(1...31, id: \.self) { Text("每月 \($0) 日").tag($0) }
                    }
                } header: {
                    Text(store.card.name)
                } footer: {
                    Text("按北京时间，账单日全天计入本期。还款日取出账后的首个指定日期，短月取月末。改动会重算已有账期，不会修改账本记录。")
                }.jizhangThemedRow()
                Section {
                    Picker("还款提醒", selection: $store.draft.reminderDays) {
                        Text("关闭").tag(Int?.none)
                        Text("当天").tag(Optional(0))
                        ForEach(1...14, id: \.self) { Text("提前 \($0) 天").tag(Optional($0)) }
                    }
                } footer: {
                    Text("进入账户页时显示最早一笔待还提醒，结清后自动更新。不会发送系统通知。")
                }.jizhangThemedRow()
                if let error = store.error { Text(error).jizhangThemedRow() }
            }
            .jizhangThemedList()
            .disabled(store.saving || store.locked)
            .navigationTitle("账期和提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.locked ? "关闭" : "取消") { dismiss() }.disabled(store.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { if await store.save(api: api) { dismiss() } }
                    }.disabled(store.saving || store.locked || !store.draft.valid || store.card.settings == store.draft)
                }
            }
            .interactiveDismissDisabled(store.saving)
        }
    }
}
