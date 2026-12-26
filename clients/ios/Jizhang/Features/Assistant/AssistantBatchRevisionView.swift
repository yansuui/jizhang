import SwiftUI

@MainActor
struct AssistantBatchRevisionView: View {
    @ObservedObject var assistant: AssistantStore
    let conversationID: String
    let card: JSONValue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft = AssistantBatchDraft()
    @State private var choices = AssistantDraftChoices()
    @State private var loading = true
    @State private var failure: String?
    @State private var submitting = false

    private var palette: AppThemePalette { preset.palette(for: colorScheme) }
    private var actionID: String { card["actionId"].stringValue ?? "" }
    private var key: String { "revise:" + actionID }
    private var retained: JSONValue? { assistant.workspacePendingBodies[key]?["arguments"] }
    private var busy: Bool { submitting || assistant.workspaceBusy.contains(key) }
    private var locked: Bool { busy || retained != nil || loading || failure != nil }
    private var arguments: JSONValue? { retained ?? draft.arguments(choices: choices) }

    var body: some View {
        List {
            if loading {
                ProgressView("正在核对批量草案…").jizhangThemedRow()
            }
            if let failure {
                Section {
                    Text(failure).font(.subheadline).foregroundStyle(palette.warningTint).jizhangThemedRow()
                    Button("重新读取") { Task { await load() } }.disabled(loading || busy).jizhangThemedRow()
                }
            }
            if !draft.rows.isEmpty {
                Section {
                    Text("已选择 \(draft.selected.count) / \(draft.rows.count) 笔").font(.headline).jizhangThemedRow()
                    Text("仅勾选的账单会进入新预览。修改后会重新核对金额和重复线索，确认前不会入账。")
                        .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                    Menu {
                        ForEach(choices.accounts) { account in
                            Button(account.name) { draft.setAccount(account.id) }
                        }
                    } label: {
                        Label("统一设置所选账户", systemImage: "wallet.pass")
                    }
                    .disabled(locked || draft.selected.isEmpty || choices.accounts.isEmpty)
                    .jizhangThemedRow()
                }
                Section("逐笔核对") {
                    ForEach($draft.rows) { $item in
                        AssistantBatchEditableRow(item: $item, choices: choices, api: assistant.api)
                            .disabled(locked)
                            .jizhangThemedRow()
                    }
                }
            }
            Section {
                if retained != nil && !busy {
                    Text("上次调整的结果待核对。重试会使用相同的账单和选择。")
                        .font(.footnote).foregroundStyle(palette.warningTint).jizhangThemedRow()
                } else if !locked && arguments == nil {
                    Text(draft.selected.isEmpty ? "请至少选择一笔账单。" : "请补全所选账单中标记的内容，或取消勾选。")
                        .font(.footnote).foregroundStyle(palette.warningTint).jizhangThemedRow()
                }
                if let notice = assistant.thread(conversationID).actionNotice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                }
                Button {
                    guard !busy, let arguments else { return }
                    submitting = true
                    Task {
                        defer { submitting = false }
                        if await assistant.reviseDraft(card, in: conversationID, arguments: arguments) { dismiss() }
                    }
                } label: {
                    if busy { ProgressView("正在核对…") }
                    else { Text(retained == nil ? "生成所选账单的新预览" : "核对并重试原调整") }
                }
                .buttonStyle(.jizhangProminent)
                .disabled(busy || loading || (failure != nil && retained == nil) || arguments == nil ||
                          !assistant.canRevise(on: card, in: conversationID))
                .jizhangThemedRow()
            }
        }
        .jizhangThemedList().jizhangDecimalKeyboardToolbar()
        .navigationTitle("调整批量草案").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) } }
        .interactiveDismissDisabled(busy)
        .task { await load() }
    }

    private func load() async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            if let retained {
                draft = try AssistantBatchDraft(arguments: retained)
            } else {
                let path = AssistantWorkspacePath.base(conversationID) + "/actions/" + AssistantPath.segment(actionID)
                let response: JSONValue = try await assistant.api.request(path)
                let action = response["action"]
                guard action["id"].stringValue == actionID, action["conversationId"].stringValue == conversationID,
                      action["toolName"].stringValue == "transaction.batch-create", action["status"].stringValue == "pending" else {
                    throw AssistantProtocolError.invalidSnapshot
                }
                var initial = try AssistantBatchDraft(arguments: action["arguments"])
                guard let rows = card["preview"]["rows"].arrayValue, rows.count == initial.rows.count,
                      card["affected"]["count"].intValue == Int64(rows.count) else { throw AssistantProtocolError.invalidSnapshot }
                for index in rows.indices {
                    initial.rows[index].duplicateHint = AssistantBatchPreview.duplicateHint(rows[index])
                }
                guard !Task.isCancelled else { return }
                draft = initial
            }
            async let accounts: LedgerPage<LedgerAccount> = assistant.api.request("/accounts")
            async let categories: LedgerPage<LedgerCategory> = assistant.api.request("/categories")
            let (accountPage, categoryPage) = try await (accounts, categories)
            guard !Task.isCancelled else { return }
            choices = AssistantDraftChoices(accounts: accountPage.items, categories: categoryPage.items)
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

@MainActor
private struct AssistantBatchEditableRow: View {
    @Binding var item: AssistantBatchDraft.Item
    let choices: AssistantDraftChoices
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var pickingDate = false
    @State private var proposedDate = Date()
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $item.included) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(item.id + 1). " + (item.note.isEmpty ? item.kind : item.note)).font(.headline)
                    if let cents = item.cents {
                        AssistantMoneyText(text: item.kind + " " + LedgerFormat.money(cents), font: .subheadline)
                    }
                    Text([choices.name(resource: "accounts", selected: item.account),
                          choices.name(resource: "categories", selected: item.category),
                          item.date.map { LedgerFormat.date($0) } ?? "待选日期"].joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let hint = item.duplicateHint {
                Label("原预览" + hint, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(palette.warningTint)
            }
            if item.included {
                let issues = item.issues(choices)
                if !issues.isEmpty {
                    Text("请核对" + issues.joined(separator: "、")).font(.caption).foregroundStyle(palette.warningTint)
                }
                if !item.changedFields.isEmpty {
                    Text("已改动 " + item.changedFields.map(AssistantPreviewFormat.label).joined(separator: "、"))
                        .font(.caption).foregroundStyle(palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5))
                }
                DisclosureGroup("编辑第 \(item.id + 1) 笔") { fields.padding(.top, 8) }
            }
        }
        .padding(.vertical, 6)
        .sheet(isPresented: $pickingDate) { dateSheet }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("收支类型", selection: Binding(get: { item.type }, set: { item.selectType($0, choices: choices) })) {
                if item.type == -1 { Text("请选择").tag(Int64(-1)).disabled(true) }
                Text("支出").tag(Int64(0))
                Text("收入").tag(Int64(1))
            }
            .pickerStyle(.segmented)
            TextField("金额（元）", text: $item.amount)
                .keyboardType(.decimalPad).monospacedDigit().accessibilityLabel("金额，元")
            Picker("账户", selection: $item.account) {
                if !choices.accounts.contains(where: { $0.id == item.account }) { Text("请选择账户").tag(item.account) }
                ForEach(choices.accounts) { account in Text(account.name).tag(account.id) }
            }
            let categories = choices.items(resource: "categories", type: item.type, query: "")
            Picker("分类", selection: $item.category) {
                if !categories.contains(where: { $0.id == item.category }) { Text("请选择分类").tag(item.category) }
                ForEach(categories) { category in
                    Text([category.detail, category.name].compactMap { $0 }.joined(separator: " · ")).tag(category.id)
                }
            }
            .disabled(item.type < 0)
            Button {
                proposedDate = item.date.map { Date(timeIntervalSince1970: Double($0) / 1_000) } ?? Date()
                pickingDate = true
            } label: {
                Label(item.date.map { LedgerFormat.date($0) } ?? "选择日期（北京时间）", systemImage: "calendar")
            }
            .buttonStyle(.jizhangSecondaryCompact)
            Picker("资金用途", selection: $item.purpose) {
                Text("未指定").tag(Optional<LedgerPurpose>.none)
                ForEach(LedgerPurpose.allCases) { purpose in Text(purpose.title).tag(Optional(purpose)) }
            }
            TextField("商户或备注", text: $item.note, axis: .vertical)
            AssistantDraftTagsField(api: api, tags: $item.tags)
        }
    }

    private var dateSheet: some View {
        NavigationStack {
            Form {
                DatePicker("日期", selection: $proposedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.calendar, LedgerBillDates.calendar)
                    .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                    .jizhangThemedRow()
            }
            .jizhangThemedList()
            .navigationTitle("选择日期（北京时间）").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { pickingDate = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用所选日期") {
                        item.date = LedgerBillDates.milliseconds(LedgerBillDates.calendar.startOfDay(for: proposedDate))
                        pickingDate = false
                    }
                }
            }
        }
    }
}

@MainActor
private struct AssistantDraftTagsField: View {
    let api: APIClient
    @Binding var tags: [String]
    @State private var pickingTags = false
    @State private var tagsText = ""

    var body: some View {
        Button {
            tagsText = tags.joined(separator: "，")
            pickingTags = true
        } label: {
            Label(tags.isEmpty ? "选择标签" : "标签 " + tags.joined(separator: "、"), systemImage: "tag")
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(.jizhangSecondaryCompact)
        .sheet(isPresented: $pickingTags, onDismiss: {
            guard tagsText != tags.joined(separator: "，") else { return }
            tags = LedgerBillTagSelection.names(in: tagsText)
        }) {
            LedgerEditorTagPickerSheet(api: api, tagsText: $tagsText)
        }
    }
}
