import SwiftUI

private struct LoanEditorTarget: Identifiable {
    let id = UUID()
    let book: LedgerLoanBook
    let loan: LedgerLoan?
}

@MainActor struct LedgerLoansView: View {
    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: LedgerLoanStore
    @State private var editing: LoanEditorTarget?
    @State private var interestBill: LedgerBillSelection?
    @Environment(\.scenePhase) private var phase

    init(api: APIClient) {
        self.api = api
        _store = StateObject(wrappedValue: LedgerLoanStore(api: api))
    }

    var body: some View {
        List {
            if store.busy { LedgerLoadingView(title: "正在核对借款记录…") }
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
                Section {
                    metric("借出待收", book.receivableCents)
                    metric("借入待还", book.payableCents)
                    Button { editing = LoanEditorTarget(book: book, loan: nil) } label: {
                        Label("登记借入或借出", systemImage: "plus.circle.fill")
                    }.disabled(!store.writable)
                } footer: {
                    Text("本金往来只改变账户余额和应收应付。利息按实际收付记入收支。到期日按北京时间计算。")
                }.jizhangThemedRow()
                if book.items.isEmpty {
                    LedgerEmptyView(title: "暂无借款记录", symbol: "arrow.left.arrow.right")
                }
                group("待处理", book: book, loans: book.items.filter { $0.status != .settled })
                group("已结清", book: book, loans: book.items.filter { $0.status == .settled })
            }
        }
        .jizhangThemedList()
        .navigationTitle("借入借出")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: api.ledgerRevision) { await store.load() }
        .refreshable { await store.load() }
        .onChange(of: phase) { _, value in
            if value == .active && editing == nil { Task { await store.load() } }
        }
        .sheet(item: $interestBill) { bill in
            LedgerLinkedBillDetail(api: api, id: bill.id)
        }
        .sheet(item: $editing) { target in
            LoanEditor(target: target, store: store)
        }
    }

    @ViewBuilder private func group(_ title: String, book: LedgerLoanBook, loans: [LedgerLoan]) -> some View {
        if !loans.isEmpty {
            Section(title) {
                ForEach(loans) { loan in
                    DisclosureGroup {
                        details(loan, book: book)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(loan.direction.title + " · " + (privacy.isBalanceHidden ? "称呼已隐藏" : loan.counterparty))
                                .font(.headline)
                            let label = loan.status == .settled ? "原本金" : loan.direction.balance
                            Text(label + "  " + money(loan.status == .settled ? loan.principalCents : loan.remainingCents))
                                .monospacedDigit().privacySensitive()
                            Text(loan.status.title + " · " + (loan.dueDay.map { $0 + " 到期" } ?? "无到期日"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                }
            }.jizhangThemedRow()
        }
    }

    @ViewBuilder private func details(_ loan: LedgerLoan, book: LedgerLoanBook) -> some View {
        Text(LedgerFormat.date(loan.date, time: true) + " · " + loan.accountName).font(.subheadline)
        metric("原本金", loan.principalCents)
        metric(loan.direction == .borrow ? "已还本金" : "已收本金", loan.repaidCents)
        metric(loan.direction == .borrow ? "已付利息" : "已收利息", loan.interestCents)
        if loan.status != .settled {
            Button(loan.direction.action) { editing = LoanEditorTarget(book: book, loan: loan) }
                .disabled(!store.writable)
        }
        ForEach(loan.repayments.reversed()) { row in
            VStack(alignment: .leading, spacing: 6) {
                Text(LedgerFormat.date(row.date, time: true) + " · " + row.accountName)
                    .font(.subheadline.weight(.medium))
                metric("本金", row.principalCents)
                if let id = row.interestTransactionId {
                    metric("利息", row.interestCents)
                    if !privacy.isBalanceHidden {
                        Button("查看利息账单") { interestBill = LedgerBillSelection(id: id) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func money(_ amount: Int64) -> String {
        privacy.isBalanceHidden ? "••••" : LedgerFormat.wrappingMoney(amount)
    }

    private func metric(_ label: String, _ amount: Int64) -> some View {
        LabeledContent(label, value: money(amount)).monospacedDigit().privacySensitive()
    }
}

@MainActor struct LedgerLinkedBillDetail: View {
    let api: APIClient
    let id: String
    @StateObject private var metadata = LedgerResource<LedgerMetadata>()

    var body: some View {
        Group {
            if let value = metadata.value {
                LedgerBillDetailSheet(api: api, transactionID: id, metadata: value)
            } else if let message = metadata.error {
                LedgerErrorView(message: message, showingPrevious: false) { Task { await load() } }
            } else {
                LedgerLoadingView()
            }
        }.task { await load() }
    }

    private func load() async {
        await metadata.load { try await LedgerMetadata.load(api: api) }
    }
}

@MainActor private struct LoanEditor: View {
    let target: LoanEditorTarget
    @ObservedObject var store: LedgerLoanStore
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draft = LedgerLoanDraft()
    @State private var review: LedgerLoanWrite?
    @State private var error: String?

    private var title: String { target.loan?.direction.action ?? "登记借款" }
    private var receiving: Bool {
        if let loan = target.loan { return loan.direction == .lend }
        return draft.direction == .borrow
    }

    var body: some View {
        NavigationStack {
            Form {
                if let loan = target.loan {
                    repayment(loan)
                } else {
                    opening
                }
                Section {
                    Picker(receiving ? "收款账户" : "付款账户", selection: $draft.accountID) {
                        Text("请选择").tag("")
                        ForEach(target.book.accounts) { item in Text(item.name).tag(item.id) }
                    }
                    DatePicker("实际时间", selection: $draft.date, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                } footer: {
                    Text("请按实际收付填写。确认后保留历史记录，不能单独修改或删除关联的利息账单。")
                }.jizhangThemedRow()
                if let error { Text(error).jizhangThemedRow() }
                if let notice = store.notice { Text(notice).jizhangThemedRow() }
            }
            .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .disabled(!store.writable)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(store.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("核对") {
                        do { review = try draft.write(book: target.book, loan: target.loan) }
                        catch { self.error = error.localizedDescription }
                    }.disabled(!store.writable)
                }
            }
            .alert("确认" + title + "？", isPresented: Binding(
                get: { review != nil }, set: { if !$0 { review = nil } }
            ), presenting: review) { write in
                Button("确认入账") {
                    Task {
                        await store.confirm(write)
                        dismiss()
                    }
                }
                Button("返回修改", role: .cancel) {}
            } message: { write in
                Text(summary(write))
            }
            .interactiveDismissDisabled(store.busy)
        }
    }

    private var opening: some View {
        Section {
            Picker("方向", selection: $draft.direction) {
                ForEach(LedgerLoanDirection.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            TextField("对方称呼", text: $draft.counterparty).privacySensitive()
            amount("本金（元）", $draft.principal)
            Toggle("设置到期日", isOn: $draft.hasDueDay)
            if draft.hasDueDay {
                DatePicker("到期日", selection: $draft.due, displayedComponents: .date)
            }
        }.jizhangThemedRow()
    }

    private func repayment(_ loan: LedgerLoan) -> some View {
        Section {
            LabeledContent(loan.direction.balance, value: privacy.isBalanceHidden ? "••••" : LedgerFormat.wrappingMoney(loan.remainingCents))
            amount("本次本金（元）", $draft.principal)
            Button("填入剩余本金") { draft.principal = LedgerTransactionDraft.amountText(loan.remainingCents) }
            amount("本次利息（可选）", $draft.interest)
            if !draft.interest.isEmpty {
                Picker("利息分类", selection: $draft.categoryID) {
                    Text("请选择").tag("")
                    ForEach(target.book.categories.filter { $0.type == loan.direction.interestType }) { item in
                        Text(item.name).tag(item.id)
                    }
                }
            }
        } footer: {
            Text("只付或只收利息时可留空本金。归还全部剩余本金后自动结清。")
        }.jizhangThemedRow()
    }

    private func amount(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text).keyboardType(.decimalPad).monospacedDigit().privacySensitive()
    }

    private func summary(_ write: LedgerLoanWrite) -> String {
        let name = target.book.accounts.first { $0.id == draft.accountID }?.name ?? ""
        let heading = (target.loan?.direction.title ?? draft.direction.title) + " · " + name
        if privacy.isBalanceHidden { return heading + "，金额已隐藏。请确认已核对输入。" }
        let principal = write.body["principalCents"].intValue ?? 0
        let interest = write.body["interestCents"].intValue ?? 0
        let total = (receiving ? "收款 " : "付款 ") + LedgerFormat.money(principal + interest)
        let detail = "本金 " + LedgerFormat.money(principal) + "，利息 " + LedgerFormat.money(interest)
        let status = target.loan?.remainingCents == principal ? "。本次将结清" : ""
        let party = target.loan?.counterparty ?? draft.counterparty
        let when = LedgerFormat.date(LedgerBillDates.milliseconds(draft.date), time: true)
        return [heading + " · " + party, when, total, detail + status].joined(separator: "\n")
    }
}
