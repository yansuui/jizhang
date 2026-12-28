import SwiftUI
import Combine

enum LedgerTransferEditError: LocalizedError, Equatable {
    case missingFromAccount, missingToAccount, sameAccount, notEnoughAccounts, reusedAccount
    var errorDescription: String? {
        switch self {
        case .missingFromAccount: return "请选择转出账户。"
        case .missingToAccount: return "请选择转入账户。"
        case .sameAccount: return "转出和转入账户不能相同。"
        case .notEnoughAccounts: return "至少需要两个可用账户才能转账。"
        case .reusedAccount: return "转账账户已停用，请重新选择。"
        }
    }
}

struct LedgerTransferDraft: Equatable {
    var fromAccountId = ""
    var toAccountId = ""
    var amount = ""
    var date = Date()
    var note = ""

    init(transfer: LedgerTransfer? = nil) {
        guard let transfer else { return }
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

@MainActor final class LedgerTransferEditorStore: ObservableObject {
    @Published var draft: LedgerTransferDraft
    @Published private(set) var accounts: [LedgerAccount] = []
    @Published private(set) var loading = false
    @Published private(set) var ready = false
    @Published private(set) var needsAnotherAccount = false
    @Published private(set) var saving = false
    @Published private(set) var error: String?
    private let transfer: LedgerTransfer?
    private var owner: UUID?
    private var generation = 0
    private var committed = false

    init(transfer: LedgerTransfer? = nil) {
        self.transfer = transfer
        draft = LedgerTransferDraft(transfer: transfer)
    }

    func load(api: APIClient) async {
        guard !saving, owner == nil || owner == api.identity else { return }
        owner = api.identity
        generation += 1
        let ticket = generation
        loading = true
        ready = false
        needsAnotherAccount = false
        error = nil
        defer { if ticket == generation { loading = false } }
        do {
            let page: LedgerPage<LedgerAccount> = try await api.request("/accounts")
            guard owner == api.identity, generation == ticket, !Task.isCancelled else { return }
            accounts = page.items.filter { $0.disabled != true }
            needsAnotherAccount = accounts.count < 2
            try prepareSelection()
            ready = true
        } catch {
            guard owner == api.identity, generation == ticket, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func save(api: APIClient, mutation: LedgerTransferMutation) async -> Bool {
        guard owner == api.identity, !saving, ready, !committed, !mutation.locked else { return false }
        error = nil
        let fields: LedgerTransferFields
        do {
            fields = try draft.validated(usableAccounts: accounts)
        } catch {
            self.error = error.localizedDescription
            return false
        }
        saving = true
        defer { saving = false }
        let metadata = LedgerMetadata(categories: [], accounts: accounts)
        let names = metadata.accountName(fields.fromAccountId) + " → " + metadata.accountName(fields.toAccountId)
        let action = transfer.map { LedgerTransferWrite.Action.edit($0.id) } ?? .create
        committed = await mutation.submit(action, fields: fields, accountNames: names, api: api)
        if !committed, mutation.pending == nil { error = mutation.notice }
        return committed
    }

    private func prepareSelection() throws {
        if transfer == nil {
            if !accounts.contains(where: { $0.id == draft.fromAccountId }) {
                draft.fromAccountId = accounts.first?.id ?? ""
            }
            if !accounts.contains(where: { $0.id == draft.toAccountId }) || draft.toAccountId == draft.fromAccountId {
                draft.toAccountId = accounts.first { $0.id != draft.fromAccountId }?.id ?? ""
            }
        }
        guard accounts.count >= 2 else { throw LedgerTransferEditError.notEnoughAccounts }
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

    init(api: APIClient, mutation: LedgerTransferMutation, transfer: LedgerTransfer? = nil, onSaved: @escaping () -> Void) {
        self.api = api
        self.mutation = mutation
        self.onSaved = onSaved
        editing = transfer != nil
        _store = StateObject(wrappedValue: LedgerTransferEditorStore(transfer: transfer))
    }

    private var blocked: Bool { store.loading || store.saving || !store.ready || mutation.locked }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if mutation.pending != nil && !store.saving {
                        LedgerTransferRecovery(api: api, mutation: mutation) { onSaved(); dismiss() }
                    }
                    if mutation.pending == nil || store.saving {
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
                                    ForEach(store.accounts) { Text($0.name).tag($0.id) }
                                }
                                Picker("转入账户", selection: $store.draft.toAccountId) {
                                    accountOption(store.draft.toAccountId, placeholder: "请选择转入账户")
                                    ForEach(store.accounts) { Text($0.name).tag($0.id) }
                                }
                            }
                            Section("转账信息") {
                                DatePicker("日期", selection: $store.draft.date, displayedComponents: [.date, .hourAndMinute])
                                    .environment(\.locale, Locale(identifier: "zh_CN"))
                                    .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                                TextField("备注（选填）", text: $store.draft.note, axis: .vertical).lineLimit(2...5)
                            }
                            Section {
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
            .navigationTitle(editing ? "编辑转账" : "账户转账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(mutation.pending == nil ? "取消" : "关闭") { dismiss() }.disabled(mutation.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { save() } label: {
                        HStack(spacing: 6) {
                            Text("保存")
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

    private func save() { Task { if await store.save(api: api, mutation: mutation) { onSaved(); dismiss() } } }
}
