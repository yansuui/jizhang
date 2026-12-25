import SwiftUI

struct AssistantDraftRevisionView: View {
    @ObservedObject var assistant: AssistantStore
    let conversationID: String
    let card: JSONValue
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var source: JSONValue?
    @State private var edits: [String: String] = [:]
    @State private var choices = AssistantDraftChoices()
    @State private var loading = true
    @State private var loadingChoices = false
    @State private var submitting = false
    @State private var error: String?
    @State private var choicesError: String?
    private var actionID: String { card["actionId"].stringValue ?? "" }
    private var key: String { "revise:" + actionID }
    private var fields: [String] {
        AssistantPreviewFormat.ordered(Array((source?["inputSchema"]["properties"].objectValue ?? [:]).keys))
            .filter { !AssistantDraftEditing.immutable($0) }
    }
    private var frozen: Bool { assistant.workspacePendingBodies[key] != nil }
    private var busy: Bool { submitting || assistant.workspaceBusy.contains(key) }
    private var draftIssue: String? {
        guard let source, !frozen else { return nil }
        let tool = source["toolName"].stringValue
        if tool == "transaction.create", let issue = AssistantDraftEditing.transactionIssue(original: source["arguments"], edits: edits) {
            return issue
        }
        let parent = tool == "category.create"
        let field = parent ? "parentId" : "categoryId"
        guard fields.contains(field) else { return nil }
        let selected = edits[field] ?? source["arguments"][field].stringValue ?? ""
        guard !selected.isEmpty, selected != "null" else { return nil }
        let type = AssistantDraftEditing.transactionType(original: source["arguments"]["type"], edits: edits)
        if parent && type == 1 { return "收入分类不能有上级，请选择无上级分类。" }
        if loadingChoices || choicesError != nil {
            return edits["type"] != nil || edits[field] != nil ? "请先读取分类，核对所选分类与收支类型。" : nil
        }
        guard !choices.categoryMatches(selected, type: type, parent: parent) else { return nil }
        return parent ? "请选择一级支出分类作为上级，或选择无上级分类。" : "请选择当前收支类型下没有子分类的分类。"
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            Section {
                Text(card["summary"].stringValue ?? "调整草案").font(.headline).jizhangThemedRow()
                Text("修改后生成新的预览并关闭原草案；此处不会直接修改账本。")
                    .font(.subheadline).foregroundStyle(.secondary).jizhangThemedRow()
            }
            if loading { ProgressView("正在核对原草案…").jizhangThemedRow() }
            if let source {
                Section("修改内容") {
                    ForEach(fields, id: \.self) { field in
                        AssistantDraftField(field: field, schema: source["inputSchema"]["properties"][field],
                            original: source["arguments"][field], context: source["toolName"].stringValue ?? "",
                            transactionType: AssistantDraftEditing.transactionType(original: source["arguments"]["type"], edits: edits),
                            choices: choices, loadingChoices: loadingChoices,
                            text: Binding(get: { edits[field] ?? AssistantDraftEditing.fieldText(source["arguments"][field],
                                field: field, schema: source["inputSchema"]["properties"][field]) },
                                set: { edits[field] = $0 })).jizhangThemedRow()
                    }
                }.disabled(frozen || busy)
                Section("原始预览") {
                    AssistantPreviewValues(value: card["preview"], context: source["toolName"].stringValue ?? "").jizhangThemedRow()
                }
                if frozen {
                    Text("原请求结果仍需核对，修改内容已冻结。重试会使用同一份请求。")
                        .font(.caption).foregroundStyle(.secondary).jizhangThemedRow()
                }
                if let draftIssue {
                    Text(draftIssue).font(.caption).foregroundStyle(palette.warningTint).jizhangThemedRow()
                }
                Section {
                    Button {
                        guard !busy else { return }
                        submitting = true; error = nil
                        Task {
                            defer { submitting = false }
                            do {
                                let arguments = try assistant.workspacePendingBodies[key]?["arguments"] ?? AssistantDraftEditing.arguments(
                                    original: source["arguments"], schema: source["inputSchema"], edits: edits)
                                if await assistant.reviseDraft(card, in: conversationID, arguments: arguments) { dismiss() }
                            } catch { self.error = "请检查金额、数字和明细格式，再重新预览。" }
                        }
                    } label: {
                        HStack {
                            if busy { ProgressView().tint(palette.readableTint(palette.accent, on: palette.elevatedRow, minimumContrast: 4.5)) }
                            Text(frozen ? "核对并重试原请求" : "生成新的确认预览")
                        }
                    }.buttonStyle(.jizhangProminent)
                        .disabled(busy || draftIssue != nil || !assistant.canRevise(on: card, in: conversationID)).jizhangThemedRow()
                }
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(palette.warningTint).jizhangThemedRow()
                    if source == nil {
                        Button("重新读取原草案") { Task { await load() } }.buttonStyle(.jizhangSecondary).disabled(loading).jizhangThemedRow()
                    }
                }
            }
            if let choicesError {
                Section("账户和分类") {
                    Text(choicesError).font(.caption).foregroundStyle(palette.warningTint).jizhangThemedRow()
                    Button("重新读取账户和分类") { Task { await loadChoices() } }.buttonStyle(.jizhangSecondary)
                        .disabled(loadingChoices || busy).jizhangThemedRow()
                }
            }
            if let notice = assistant.thread(conversationID).actionNotice {
                Text(notice).font(.caption).foregroundStyle(palette.warningTint).jizhangThemedRow()
            }
        }
        .jizhangThemedList().jizhangDecimalKeyboardToolbar()
        .navigationTitle("调整草案").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) } }
        .interactiveDismissDisabled(busy)
        .task { await load(); await loadChoices() }
    }

    private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            let value: JSONValue = try await assistant.api.request(AssistantWorkspacePath.base(conversationID) + "/actions/" + AssistantPath.segment(actionID))
            let action = value["action"]
            guard !Task.isCancelled, action["id"].stringValue == actionID,
                  action["conversationId"].stringValue == conversationID,
                  action["status"].stringValue == "pending" || (frozen && action["status"].stringValue == "cancelled"),
                  action["arguments"].objectValue != nil, action["inputSchema"]["properties"].objectValue != nil else {
                throw AssistantProtocolError.invalidSnapshot
            }
            source = action
            if let retained = assistant.workspacePendingBodies[key]?["arguments"].objectValue {
                for (field, value) in retained where !AssistantDraftEditing.immutable(field) {
                    edits[field] = AssistantDraftEditing.fieldText(value, field: field, schema: action["inputSchema"]["properties"][field])
                }
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func loadChoices() async {
        guard !loadingChoices else { return }
        loadingChoices = true; choicesError = nil
        defer { loadingChoices = false }
        do {
            async let accounts: LedgerPage<LedgerAccount> = assistant.api.request("/accounts")
            async let categories: LedgerPage<LedgerCategory> = assistant.api.request("/categories")
            let (accountPage, categoryPage) = try await (accounts, categories)
            guard !Task.isCancelled else { return }
            choices = AssistantDraftChoices(accounts: accountPage.items, categories: categoryPage.items)
        } catch { if !Task.isCancelled { choicesError = "账户和分类名称暂时无法读取，请重试后核对所选内容。" } }
    }
}

private struct AssistantDraftField: View {
    let field: String
    let schema: JSONValue
    let original: JSONValue
    let context: String
    let transactionType: Int64?
    let choices: AssistantDraftChoices
    let loadingChoices: Bool
    @Binding var text: String
    @State private var choosingResource = false
    @State private var choosingDate = false
    @State private var proposedDate = Date()
    private var label: String { AssistantPreviewFormat.label(field) }
    private var resource: String? {
        if field.lowercased().contains("accountid") { return "accounts" }
        if field == "categoryId" { return "categories" }
        if field == "parentId" && context == "category.create" { return "parents" }
        return nil
    }

    var body: some View {
        Group {
            if let resource {
                Button { choosingResource = true } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(label).foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(loadingChoices ? "读取名称…" : choices.name(resource: resource, selected: text))
                            .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }.frame(minHeight: 44)
                }
                .disabled(loadingChoices)
                .accessibilityLabel(label).accessibilityValue(choices.name(resource: resource, selected: text))
                .sheet(isPresented: $choosingResource) {
                    NavigationStack {
                        AssistantDraftResourcePicker(choices: choices, resource: resource, type: transactionType, selected: text) {
                            text = $0; choosingResource = false
                        }
                    }
                }
            } else if let options = schema["enum"].arrayValue {
                Picker(label, selection: $text) {
                    if !options.contains(where: { AssistantDraftEditing.text($0) == text }) {
                        Text("请选择").tag(text).disabled(true)
                    }
                    ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                        Text(AssistantPreviewFormat.scalar(option, key: field, context: context) ?? AssistantDraftEditing.text(option))
                            .tag(AssistantDraftEditing.text(option))
                    }
                }
            } else if field.hasSuffix("Cents") {
                AssistantMoneyDraftField(label: label, original: original.intValue, value: $text)
            } else if field == "date", context == "transaction.create", original == .null, Int64(text) == nil {
                Button("选择日期（北京时间）") { choosingDate = true }
                    .sheet(isPresented: $choosingDate) {
                        NavigationStack {
                            Form {
                                DatePicker("日期（北京时间）", selection: $proposedDate, displayedComponents: .date)
                                    .datePickerStyle(.graphical)
                                    .environment(\.calendar, LedgerBillDates.calendar)
                                    .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                            }
                            .navigationTitle("选择日期（北京时间）").navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) { Button("取消") { choosingDate = false } }
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("使用所选日期") {
                                        text = String(LedgerBillDates.milliseconds(LedgerBillDates.calendar.startOfDay(for: proposedDate)))
                                        choosingDate = false
                                    }
                                }
                            }
                        }
                    }
            } else if AssistantPreviewFormat.dateFields.contains(field), original.intValue != nil || Int64(text) != nil {
                // The create endpoints normalize these dates to the start of the Beijing day.
                let dayOnly = field == "date" && ["transaction.create", "transfer.create"].contains(context)
                DatePicker(label + "（北京时间）", selection: Binding(
                    get: { Date(timeIntervalSince1970: Double(Int64(text) ?? original.intValue ?? 0) / 1_000) },
                    set: { text = String(LedgerBillDates.editedMilliseconds($0, original: original.intValue)) }),
                    displayedComponents: dayOnly ? .date : [.date, .hourAndMinute])
                    .environment(\.calendar, LedgerBillDates.calendar).environment(\.timeZone, LedgerBillDates.calendar.timeZone)
            } else if schema["type"].stringValue == "boolean" || original.boolValue != nil {
                Toggle(label, isOn: Binding(get: { text == "true" }, set: { text = $0 ? "true" : "false" }))
            } else if schema["type"].stringValue == "object" || schema["type"].stringValue == "array" || original.objectValue != nil || original.arrayValue != nil {
                DisclosureGroup(label) {
                    TextEditor(text: $text).font(.system(.footnote, design: .monospaced)).frame(minHeight: 130).accessibilityLabel(label + "明细")
                    Text("调整明细后重新预览，确认前不会执行。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    TextField("请输入" + label, text: $text, axis: .vertical).accessibilityLabel(label)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
        }
    }
}

private struct AssistantMoneyDraftField: View {
    let label: String
    let original: Int64?
    @Binding var value: String
    @State private var display = ""
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 6) {
            Text(label + "（元）").font(.caption).foregroundStyle(.secondary)
            TextField("0.00", text: Binding(get: { display }, set: { next in
                display = next
                value = AssistantDraftEditing.moneyCents(next).map { String($0) } ?? "invalid-money"
            })).keyboardType(.decimalPad).accessibilityLabel(label + "，元")
            if !display.isEmpty && AssistantDraftEditing.moneyCents(display) == nil {
                Text("请输入最多两位小数的有效金额。").font(.caption).foregroundStyle(palette.warningTint)
            }
        }
        .onAppear {
            if display.isEmpty, let cents = Int64(value) ?? original {
                display = NSDecimalNumber(value: cents).dividing(by: NSDecimalNumber(value: 100)).stringValue
            }
        }
    }
}

private struct AssistantDraftResourcePicker: View {
    let choices: AssistantDraftChoices
    let resource: String
    let type: Int64?
    let selected: String
    let onSelect: (String) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let items = choices.items(resource: resource, type: type, query: query)
        List {
            if items.isEmpty {
                LedgerEmptyView(title: "没有可选项", message: query.isEmpty ? "请先添加可用的账户或对应收支分类。" : "试试其他搜索词。")
                    .jizhangThemedRow()
            }
            ForEach(items) { item in
                Button { onSelect(item.id) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).foregroundStyle(.primary)
                            if let detail = item.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 8)
                        if item.id == selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }.frame(minHeight: 44)
                }
                .accessibilityLabel(item.name).accessibilityValue(item.id == selected ? "已选中" : "未选中")
                .accessibilityAddTraits(item.id == selected ? .isSelected : [])
                .jizhangThemedRow()
            }
        }
        .jizhangThemedList().searchable(text: $query, prompt: "搜索名称")
        .navigationTitle(resource == "accounts" ? "选择账户" : resource == "parents" ? "选择上级分类" : "选择分类").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
    }
}
