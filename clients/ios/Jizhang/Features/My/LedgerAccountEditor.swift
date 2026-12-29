import SwiftUI

@MainActor struct LedgerAccountEditor: View {
    let api: APIClient
    private let onSaved: (LedgerAccount) -> Void
    @StateObject private var store: LedgerAccountEditorStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmingBalance = false

    init(api: APIClient, account: LedgerAccountBalance? = nil, onSaved: @escaping (LedgerAccount) -> Void = { _ in }) {
        self.api = api
        self.onSaved = onSaved
        _store = StateObject(wrappedValue: LedgerAccountEditorStore(api: api, account: account))
    }

    private var previous: Int64 { store.account?.initialBalanceCents ?? 0 }
    private var impact: String {
        do { return try store.draft.impact(from: previous) }
        catch { return error.localizedDescription }
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            Form {
                Section("账户信息") {
                    TextField("账户名称", text: $store.draft.name)
                        .accessibilityIdentifier("account.name")
                    Picker("账户类型", selection: $store.draft.type) {
                        ForEach(0...5, id: \.self) { type in
                            Text(LedgerFormat.accountType(type)).tag(type)
                        }
                    }
                }.jizhangThemedRow()

                Section {
                    TextField("图标名称（可选）", text: $store.draft.icon)
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("account.icon")
                    TextField("颜色十六进制（可选）", text: $store.draft.colorHex)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("account.color")
                    Toggle("设为默认支付账户", isOn: $store.draft.isDefaultPayment)
                    Toggle("计入资产总览", isOn: $store.draft.includeInAssets)
                } header: {
                    Text("账户外观与范围")
                } footer: {
                    Text("默认支付账户用于新建账单的首选账户。取消计入资产总览后，账户本身和对账仍保留，但不会进入首页资产合计。")
                }.jizhangThemedRow()

                Section {
                    HStack {
                        Text("¥")
                        TextField("0.00", text: $store.draft.amount)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                            .accessibilityLabel("初始余额，单位元")
                            .accessibilityIdentifier("account.opening")
                        Button("正负号") { store.draft.toggleSign() }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                            .accessibilityLabel("切换正负号")
                    }
                    if store.account != nil {
                        LedgerFieldRow(title: "原初始余额", value: LedgerFormat.money(previous))
                    }
                    Text(impact).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("初始余额")
                } footer: {
                    Text("填写开始记账时的金额，欠款用负数。修改初始余额会影响当前余额，已有流水保持不变。")
                }.jizhangThemedRow()

                if let error = store.error {
                    Text(error).font(.footnote)
                        .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                        .jizhangThemedRow()
                }
            }
            .disabled(store.saving || store.locked)
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .navigationTitle(store.account == nil ? "新增账户" : "编辑账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.locked ? "关闭" : "取消") { dismiss() }.disabled(store.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if store.account != nil, let next = try? store.draft.initialCents(), next != previous {
                            confirmingBalance = true
                        } else {
                            save()
                        }
                    } label: {
                        if store.saving { ProgressView() } else { Text("保存") }
                    }.disabled(store.saving || store.locked)
                }
            }
            .alert("确认修改初始余额？", isPresented: $confirmingBalance) {
                Button("取消", role: .cancel) {}
                Button("确认修改") { save() }
            } message: {
                Text(impact)
            }
            .interactiveDismissDisabled(store.saving)
            .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }
    }

    private func save() {
        Task {
            if let account = await store.save(api: api) {
                onSaved(account)
                dismiss()
            }
        }
    }
}

@MainActor struct LedgerAccountActions: View {
    let api: APIClient
    let account: LedgerAccountBalance
    let usableCount: Int
    @State private var editing = false
    @State private var busy = false
    @State private var confirmation: String?
    @State private var error: String?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        LedgerCard {
            Button { editing = true } label: {
                Label("编辑账户", systemImage: "pencil").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .accessibilityIdentifier("account.edit")
            if account.disabled == nil || account.updatedAt == nil || account.isBuiltin == nil {
                Text("升级服务器后可管理账户停用状态。").font(.footnote).foregroundStyle(.secondary)
            } else if account.isBuiltin == true {
                Text("默认账户始终可用。").font(.footnote).foregroundStyle(.secondary)
            } else if account.disabled == true {
                Text("已停用，余额仍计入总额。启用后可继续记账，周期规则可能补生成待确认记录。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("重新启用账户") { changeStatus(disabled: false) }.frame(minHeight: 44)
            } else if usableCount <= 1 {
                Text("至少保留一个可用账户。").font(.footnote).foregroundStyle(.secondary)
            } else {
                Button("停用账户") { previewSuspension() }.frame(minHeight: 44)
            }
            if busy { ProgressView() }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        }
        .disabled(busy)
        .tint(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
        .sheet(isPresented: $editing) { LedgerAccountEditor(api: api, account: account) }
        .alert("停用「\(account.name)」？", isPresented: Binding(
            get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { _ in
            Button("取消", role: .cancel) {}
            Button("确认停用", role: .destructive) { changeStatus(disabled: true) }
        } message: { Text($0) }
    }

    private var path: String { "/accounts/" + LedgerURL.segment(account.id) }

    private func previewSuspension() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let usage: LedgerAccountUsage = try await api.request(path + "/usage")
                confirmation = try usage.confirmation(for: account)
            } catch {
                self.error = "无法核对停用影响，请刷新后重试。" + error.localizedDescription
            }
        }
    }

    private func changeStatus(disabled: Bool) {
        guard !busy, let version = account.updatedAt else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let body: JSONValue = .object(["disabled": .bool(disabled), "expectedUpdatedAt": .integer(version)])
                let result: LedgerAccount = try await api.request(path + "/status", method: "POST", body: body)
                guard result.id == account.id, result.disabled == disabled else { throw LedgerDataError.invalidResponse }
                api.notifyLedgerChanged()
            } catch let failure as APIError where failure.isDefinitiveWriteRejection {
                self.error = failure.localizedDescription
            } catch {
                self.error = "操作结果未确认，请返回账户列表刷新核对。"
                api.notifyLedgerChanged()
            }
        }
    }
}
