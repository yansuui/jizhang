import SwiftUI
import Combine

enum LedgerTransferEditError: LocalizedError, Equatable {
    case missingFromAccount, missingToAccount, sameAccount, notEnoughAccounts, reusedAccount, noCache
    var errorDescription: String? {
        switch self {
        case .missingFromAccount: return "请选择转出账户。"
        case .missingToAccount: return "请选择转入账户。"
        case .sameAccount: return "转出和转入账户不能相同。"
        case .notEnoughAccounts: return "至少需要两个可用账户才能转账。"
        case .noCache: return "尚无可用的账户缓存，请先联网打开一次转账页。"
        case .reusedAccount: return "转账账户已停用，请重新选择。"
        }
    }
}

struct LedgerTransferDraft: Codable, Equatable {
    var fromAccountId = ""
    var toAccountId = ""
    var amount = ""
    var date = Date()
    var note = ""

    init(transfer: LedgerTransfer? = nil) {
        if let transfer { self = LedgerTransferDraft(LedgerTransferFields(transfer)) }
    }

    init(_ transfer: LedgerTransferFields) {
        fromAccountId = transfer.fromAccountId
        toAccountId = transfer.toAccountId
        amount = LedgerTransactionDraft.amountText(transfer.amountCents)
        date = Date(timeIntervalSince1970: Double(transfer.date) / 1_000)
        note = transfer.note
    }

    /// A transfer is neither income nor expense, so it only carries two accounts, an amount,
    /// a date and a note. The server remains authoritative for both accounts being usable.
    func body(usableAccounts: [LedgerAccount]) throws -> JSONValue {
        .object(try validated(usableAccounts: usableAccounts).values)
    }

    func validated(usableAccounts: [LedgerAccount]) throws -> LedgerTransferFields {
        guard !fromAccountId.isEmpty else { throw LedgerTransferEditError.missingFromAccount }
        guard !toAccountId.isEmpty else { throw LedgerTransferEditError.missingToAccount }
        guard fromAccountId != toAccountId else { throw LedgerTransferEditError.sameAccount }
        guard usableAccounts.contains(where: { $0.id == fromAccountId }),
              usableAccounts.contains(where: { $0.id == toAccountId }) else { throw LedgerTransferEditError.reusedAccount }
        return LedgerTransferFields(fromAccountId: fromAccountId, toAccountId: toAccountId,
                                    amountCents: try LedgerTransactionDraft.cents(amount),
                                    date: LedgerBillDates.milliseconds(date), note: note)
    }
}

struct LedgerTransferFields: Codable, Equatable {
    let fromAccountId: String
    let toAccountId: String
    let amountCents: Int64
    let date: Int64
    let note: String

    var values: [String: JSONValue] {
        ["fromAccountId": .string(fromAccountId), "toAccountId": .string(toAccountId),
         "amountCents": .integer(amountCents), "date": .integer(date), "note": .string(note)]
    }
}

extension LedgerTransferFields {
    init(_ row: LedgerTransfer) {
        self.init(fromAccountId: row.fromAccountId, toAccountId: row.toAccountId,
                  amountCents: row.amountCents, date: row.date, note: row.note)
    }
}

/// A shortcut into the ordinary transfer workflow. No payment is inferred from a statement.
struct LedgerCardRepayment: Identifiable {
    let id: String
    let updatedAt: Int64
    let owner: UUID

    @MainActor init(api: APIClient, installment: LedgerInstallment) {
        id = installment.accountId
        updatedAt = installment.accountUpdatedAt
        owner = api.identity
    }

    @MainActor init(api: APIClient, card: LedgerCreditCard) {
        id = card.id
        updatedAt = card.updatedAt
        owner = api.identity
    }
}

@MainActor final class LedgerTransferEditorStore: ObservableObject {
    @Published var draft: LedgerTransferDraft
    @Published private(set) var accounts: [LedgerAccount] = []
    @Published private(set) var loading = false
    @Published private(set) var ready = false
    @Published private(set) var needsAnotherAccount = false
    @Published private(set) var saving = false
    @Published private(set) var error: String?
    @Published private(set) var usingCachedOptions = false
    @Published private(set) var recordedLocally = false
    private var options: LedgerOfflineOptions?
    private let localID: UUID?
    let repayment: LedgerCardRepayment?
    private var restored = false
    private let transfer: LedgerTransfer?
    var canSaveDraft: Bool { ready && options != nil && !recordedLocally && !saving }
    private var owner: UUID?
    private var generation = 0
    private var committed = false

    init(transfer: LedgerTransfer? = nil, localID: UUID? = nil, repayment: LedgerCardRepayment? = nil) {
        self.repayment = repayment
        self.localID = localID
        self.transfer = transfer
        draft = LedgerTransferDraft(transfer: transfer)
        if let repayment { draft.toAccountId = repayment.id }
    }

    func load(api: APIClient) async {
        guard !saving, !recordedLocally, owner == nil || owner == api.identity,
              repayment == nil || repayment?.owner == api.identity else { return }
        owner = api.identity
        generation += 1
        let ticket = generation
        loading = true
        ready = false
        needsAnotherAccount = false
        error = nil
        defer { if ticket == generation { loading = false } }
        do {
            let local = try localEntry(api: api)
            if let local { draft = local.draft }
            let previous = options
            let choices = try await loadChoices(api: api)
            guard owner == api.identity, generation == ticket, !Task.isCancelled else { return }
            accounts = choices.accounts
            options = choices.options
            usingCachedOptions = choices.cached
            needsAnotherAccount = accounts.count < 2
            if let options, localID != nil || previous != nil {
                recheckSelections(in: options, local: local, previous: previous)
                restored = true
            } else {
                prepareSelection()
            }
            if let repayment {
                guard localID == nil, transfer == nil, draft.toAccountId == repayment.id,
                      accounts.contains(where: { $0.id == repayment.id && $0.type == 2 && $0.updatedAt == repayment.updatedAt })
                else { throw LedgerAccountEditError.stale }
            }
            guard !needsAnotherAccount else { throw LedgerTransferEditError.notEnoughAccounts }
            ready = true
        } catch {
            guard owner == api.identity, generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    private func localEntry(api: APIClient) throws -> LedgerLocalTransfer? {
        guard let localID else { return nil }
        guard transfer == nil, let bills = api.offlineBills, bills.current(api),
              let entry = bills.transfers.entries.first(where: { $0.id == localID && $0.status != .posted })
        else { throw LedgerOfflineError.changed }
        return restored ? nil : entry
    }

    private func loadChoices(api: APIClient) async throws
        -> (accounts: [LedgerAccount], options: LedgerOfflineOptions?, cached: Bool) {
        if transfer == nil, let bills = api.offlineBills {
            do {
                let result = try await bills.options(api: api)
                if result.values.transferOperationVersion == 1 {
                    return (result.values.accounts.map(\.pickerItem), result.values, result.cached)
                }
                if result.cached { throw LedgerOfflineError.upgrade }
            } catch let failure as APIError where failure.status == 404 {
                // Old servers may only accept a fresh online form below.
            } catch LedgerOfflineError.noCache {
                throw LedgerTransferEditError.noCache
            }
        }
        guard localID == nil, options == nil else { throw LedgerOfflineError.upgrade }
        let page: LedgerPage<LedgerAccount> = try await api.request("/accounts")
        return (page.items.filter { $0.disabled != true }, nil, false)
    }

    /// Never substitute another account for a saved selection, even if only
    /// its name or status changed while the editor was closed.
    private func recheckSelections(in choices: LedgerOfflineOptions, local: LedgerLocalTransfer?,
                                   previous: LedgerOfflineOptions?) {
        func changed(_ id: String, _ version: Int64?) -> Bool {
            !id.isEmpty && !choices.accounts.contains { $0.id == id && $0.updatedAt == version }
        }
        let from = local?.fromVersion ?? previous?.accounts.first { $0.id == draft.fromAccountId }?.updatedAt
        let to = local?.toVersion ?? previous?.accounts.first { $0.id == draft.toAccountId }?.updatedAt
        if changed(draft.fromAccountId, from) { draft.fromAccountId = "" }
        if changed(draft.toAccountId, to) { draft.toAccountId = "" }
        if draft.fromAccountId.isEmpty || draft.toAccountId.isEmpty {
            error = "请重新选择缺失或已变化的转账账户。"
        }
    }

    func saveDraft(api: APIClient) -> Bool {
        guard owner == api.identity, validDestination, canSaveDraft, let options, let mutation = api.offlineBills?.transfers else {
            return false
        }
        do {
            try mutation.store(draft, replacing: localID, options: options, confirmed: false, api: api)
            recordedLocally = true
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func save(api: APIClient, mutation: LedgerTransferMutation) async -> Bool {
        guard owner == api.identity, validDestination, !saving, ready, !committed, !recordedLocally, !mutation.locked else { return false }
        error = nil
        saving = true
        defer { saving = false }
        if let options {
            do {
                try mutation.store(draft, replacing: localID, options: options, confirmed: true, api: api)
                recordedLocally = true
                // Check connectivity again: the link may have changed during editing.
                committed = await mutation.reconcile(api: api)
                return committed
            } catch {
                self.error = error.localizedDescription
                return false
            }
        }
        let fields: LedgerTransferFields
        do {
            fields = try draft.validated(usableAccounts: accounts)
        } catch {
            self.error = error.localizedDescription
            return false
        }
        let metadata = LedgerMetadata(categories: [], accounts: accounts)
        let names = metadata.accountName(fields.fromAccountId) + " → " + metadata.accountName(fields.toAccountId)
        let action = transfer.map { LedgerTransferWrite.Action.edit($0.id) } ?? .create
        committed = await mutation.submit(action, fields: fields, accountNames: names, api: api)
        if !committed, mutation.pending == nil { error = mutation.notice }
        return committed
    }

    private var validDestination: Bool {
        repayment == nil || repayment?.id == draft.toAccountId
    }

    private func prepareSelection() {
        if let repayment {
            // Never choose the user's funding account or silently substitute a different card.
            if !accounts.contains(where: { $0.id == draft.fromAccountId && $0.id != repayment.id }) {
                draft.fromAccountId = ""
            }
            return
        }
        if transfer == nil {
            if !accounts.contains(where: { $0.id == draft.fromAccountId }) {
                draft.fromAccountId = accounts.first?.id ?? ""
            }
            if !accounts.contains(where: { $0.id == draft.toAccountId }) || draft.toAccountId == draft.fromAccountId {
                draft.toAccountId = accounts.first { $0.id != draft.fromAccountId }?.id ?? ""
            }
        }
    }
}

@MainActor struct LedgerTransferEditor: View {
    let api: APIClient
    @ObservedObject var mutation: LedgerTransferMutation
    let onSaved: () -> Void
    private let editing: Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store: LedgerTransferEditorStore
    @State private var creatingAccount = false
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    init(api: APIClient, mutation: LedgerTransferMutation, transfer: LedgerTransfer? = nil, localID: UUID? = nil,
         repayment: LedgerCardRepayment? = nil, onSaved: @escaping () -> Void) {
        self.api = api
        self.mutation = mutation
        self.onSaved = onSaved
        editing = transfer != nil
        _store = StateObject(wrappedValue: LedgerTransferEditorStore(transfer: transfer, localID: localID, repayment: repayment))
    }

    private var blocked: Bool { store.loading || store.saving || !store.ready || store.recordedLocally || mutation.locked }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if mutation.pending != nil && !store.saving {
                        LedgerTransferRecovery(api: api, mutation: mutation) { onSaved(); dismiss() }
                    }
                    if store.recordedLocally && !store.saving && mutation.pending == nil {
                        Section {
                            Text(mutation.notice ?? "本机记录已更新，请在离线转账中查看结果。")
                            Button("返回转账列表") { dismiss() }
                        }
                    } else if mutation.pending == nil || store.saving {
                        if store.loading { ProgressView("正在读取账户…") }
                        if let error = store.error {
                            Section {
                                Text(error).font(.subheadline).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                                if store.needsAnotherAccount && !mutation.locked {
                                    Button("新增账户") { creatingAccount = true }
                                        .accessibilityIdentifier("transfer.addAccount")
                                }
                                if !store.ready && !store.loading {
                                    Button("重新读取") { Task { await store.load(api: api) } }
                                }
                            }
                        }
                        Group {
                            Section {
                                HStack(alignment: .firstTextBaseline) {
                                    Text("¥").font(.title2)
                                    TextField("0.00", text: $store.draft.amount)
                                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                                        .keyboardType(.decimalPad).monospacedDigit()
                                        .accessibilityLabel("转账金额，单位元")
                                }.padding(.vertical, 8)
                            }
                            Section("转账账户") {
                                Picker("转出账户", selection: $store.draft.fromAccountId) {
                                    accountOption(store.draft.fromAccountId, placeholder: "请选择转出账户")
                                    ForEach(store.accounts.filter { $0.id != store.repayment?.id }) { Text($0.name).tag($0.id) }
                                }
                                if let card = store.repayment {
                                    LabeledContent("转入信用卡", value: store.accounts.first { $0.id == card.id }?.name ?? "请核对账户")
                                    Text("请按实际还款金额记录。这里只记一笔转账，不会向银行发起扣款。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                } else {
                                    Picker("转入账户", selection: $store.draft.toAccountId) {
                                        accountOption(store.draft.toAccountId, placeholder: "请选择转入账户")
                                        ForEach(store.accounts) { Text($0.name).tag($0.id) }
                                    }
                                }
                            }
                            Section("转账信息") {
                                DatePicker("日期", selection: $store.draft.date, displayedComponents: [.date, .hourAndMinute])
                                    .environment(\.locale, Locale(identifier: "zh_CN"))
                                    .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                                TextField("备注（选填）", text: $store.draft.note, axis: .vertical).lineLimit(2...5)
                            }
                            Section {
                                if store.canSaveDraft {
                                    if store.usingCachedOptions {
                                        Label("离线 · 确认后在前台联网时同步", systemImage: "wifi.slash")
                                    }
                                    Button("存草稿") {
                                        if store.saveDraft(api: api) { dismiss() }
                                    }
                                    .accessibilityHint("仅保存在本机，在离线转账中继续编辑")
                                }
                                Text("转账只改变两个账户的余额，不计为收入或支出。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.disabled(blocked)
                    }
                }.jizhangThemedRow()
                    .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
            }
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .navigationTitle(store.repayment != nil ? "记录信用卡还款" : (editing ? "编辑转账" : "账户转账"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(mutation.pending == nil && !store.recordedLocally ? "取消" : "关闭") { dismiss() }.disabled(mutation.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { save() } label: {
                        HStack(spacing: 6) {
                            Text(store.usingCachedOptions ? "确认同步" : "保存")
                            if store.saving { ProgressView().controlSize(.small) }
                        }
                    }.disabled(blocked)
                        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
                }
            }
            .interactiveDismissDisabled(mutation.busy)
            .sheet(isPresented: $creatingAccount) {
                LedgerAccountEditor(api: api) { _ in
                    Task { await store.load(api: api) }
                }
            }
            .task { await store.load(api: api) }
        }
    }

    /// The picker must still show a label for a disabled account rather than an empty selection.
    @ViewBuilder private func accountOption(_ id: String, placeholder: String) -> some View {
        if !store.accounts.contains(where: { $0.id == id }) {
            let title = store.ready ? "保留原账户（已停用）" : "原账户待核对"
            Text(id.isEmpty ? placeholder : title).tag(id)
        }
    }

    private func save() {
        Task {
            if await store.save(api: api, mutation: mutation) {
                onSaved()
                dismiss()
            } else if store.recordedLocally && mutation.pending?.queued == true {
                dismiss()
            }
        }
    }
}
