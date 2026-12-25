import SwiftUI
import UniformTypeIdentifiers

/// Keeps a replacement target scoped to one importer presentation, including cancellation.
struct NativeBatchFileSelection: Equatable {
    private(set) var replacingIndex: Int64?
    private(set) var pending = false

    mutating func begin(replacing index: Int64?, allowed: Bool) -> Bool {
        guard allowed, !pending, index.map({ $0 >= 0 }) ?? true else { return false }
        replacingIndex = index
        pending = true
        return true
    }

    @discardableResult mutating func finish() -> Int64? {
        let index = replacingIndex
        replacingIndex = nil
        pending = false
        return index
    }
}

@MainActor struct NativeBatchImportView: View {
    @StateObject private var store: NativeBatchImportStore
    @State private var picking = false
    @State private var fileSelection = NativeBatchFileSelection()
    @State private var actionGate = MyAsyncActionGate()
    @State private var confirmCancel = false
    @State private var removeIndex: Int64?
    @State private var duplicateRow: NativeDuplicateSelection?
    @State private var refresh = UUID()
    @Environment(\.recordJizhangNativeResult) private var recordResult
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }
    private var controlsLocked: Bool { !store.editable || fileSelection.pending || actionGate.pending }
    private var operationPending: Bool { store.busy || fileSelection.pending || actionGate.pending }
    init(api: APIClient, conversationID: String?, batchID: String?, sourceMessageID: String? = nil) {
        _store = StateObject(wrappedValue: NativeWorkspaceSessions.batch(api, conversationID: conversationID, batchID: batchID, sourceMessageID: sourceMessageID))
    }
    var body: some View {
        List {
            Group {
                fileSection
                if store.batchID != nil {
                    overview
                    if store.result == nil && !store.terminal {
                        categorySection
                        Section("核对记录 · 已选 \(store.selected.count) 条") {
                            Text("逐条选择需要导入的记录。冲突组只保留你明确选择的一条；已有和被忽略的记录不可导入。")
                                .font(.footnote).foregroundStyle(.secondary)
                            ForEach(store.rows, id: \.batchRowIdentity) { row in batchRow(row) }
                            if store.hasMore { Button("加载更多记录") { perform { await store.next() } }.disabled(controlsLocked) }
                            Button("生成所选记录的最终预览") { perform { await store.prepareReview() } }
                                .buttonStyle(.jizhangSecondaryCompact)
                                .disabled(controlsLocked || store.selected.isEmpty || !store.originalsAvailable || store.analysisRunning)
                        }
                    }
                    if let review = store.review {
                        Section(store.uncertain ? "原确认内容 · 导入结果待核对" : "最终预览") {
                            NativeImportReviewSummary(value: review["summary"])
                            if store.result == nil {
                                Button(store.uncertain ? "核对并重试同一确认" : "确认导入上面这些记录") { perform { await store.confirm() } }
                                    .buttonStyle(.jizhangProminentCompact).disabled(!store.canConfirm || operationPending)
                            }
                        }
                    }
                    if let result = store.result {
                        Section("导入完成") { Label("已确认写入", systemImage: "checkmark.circle.fill").foregroundStyle(palette.readableTint(palette.incomeTint, minimumContrast: 4.5)); AssistantPreviewValues(value: result) }
                    }
                }
                if store.busy { ProgressView("正在处理…") }
                if let error = store.error { Text(error).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5)) }
                if store.mutationPending { Button("重试原文件变更") { perform { await store.retryMutation() } }.disabled(operationPending) }
            }
            .jizhangThemedRow()
            .buttonStyle(.borderless)
            .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }
        .jizhangThemedList()
        .navigationTitle("微信 / 支付宝导入")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reportResult() }
        .onChange(of: store.result) { _, _ in reportResult() }
        .task(id: (store.batchID ?? "") + refresh.uuidString) {
            // On reopening an existing batch, discover its status before deciding to poll.
            guard store.batchID != nil else { return }
            if !fileSelection.pending && !actionGate.pending { await store.refresh() }
            for _ in 0..<200 {
                guard !Task.isCancelled, store.analysisRunning else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if !fileSelection.pending && !actionGate.pending { await store.refresh() }
                if store.error != nil { return }
            }
        }
        .fileImporter(isPresented: $picking,
                      allowedContentTypes: [.commaSeparatedText, UTType(filenameExtension: "xlsx") ?? .data],
                      allowsMultipleSelection: fileSelection.replacingIndex == nil) { result in
            // Consume the target before decoding, including when file access fails.
            guard fileSelection.pending else { return }
            let replacingIndex = fileSelection.finish()
            picking = false
            guard store.editable else { return }
            do {
                let urls = try result.get()
                guard (1...5).contains(urls.count) else { throw NativeDataError.tooManyFiles }
                let files = try urls.map { try NativeBillFile.read($0) }
                if let index = replacingIndex {
                    guard files.count == 1, let file = files.first else { throw NativeDataError.invalidFile }
                    perform { await store.mutateFiles(index: index, replacement: file) }
                } else { perform { await store.attach(files) } }
            } catch {
                if (error as NSError).code != NSUserCancelledError { store.error = error.localizedDescription }
            }
        } onCancellation: {
            // Cancelling the system picker does not invoke onCompletion.
            fileSelection.finish()
        }
        .sheet(item: $duplicateRow) { row in
            NavigationStack { NativeDuplicateComparisonView(store: store, row: row.row) }
        }
        .confirmationDialog("取消整个导入批次？", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("确认取消批次", role: .destructive) { perform { await store.cancel() } }
                .disabled(!store.canCancel || operationPending)
            Button("取消", role: .cancel) {}
        } message: { Text("不会修改账本。已经确认导入的批次不能通过取消撤销。") }
        .confirmationDialog("移除此文件并重新融合？", isPresented: Binding(
            get: { removeIndex != nil }, set: { if !$0 { removeIndex = nil } }
        ), titleVisibility: .visible, presenting: removeIndex) { index in
            Button("确认移除", role: .destructive) {
                guard !controlsLocked else { return }
                perform { await store.mutateFiles(index: index, replacement: nil) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("原有选择和审核预览将失效，需要重新核对。") }
    }
    /// Claim before scheduling, so a fast second tap cannot open a picker or edit stale rows.
    private func perform(_ operation: @escaping @MainActor () async -> Void) {
        guard !store.busy, !fileSelection.pending, let ticket = actionGate.begin() else { return }
        Task {
            defer { actionGate.finish(ticket) }
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    private func openFiles(replacing index: Int64? = nil) {
        guard fileSelection.begin(replacing: index, allowed: store.editable && !actionGate.pending) else { return }
        picking = true
    }

    private func reportResult() {
        guard store.result != nil, let id = store.batchID else { return }
        recordResult?(.object(["kind": .string("platform-import"), "batchId": .string(id)]))
    }

    private var fileSection: some View {
        Section("原始账单文件") {
            Text("选择 1–5 个微信 XLSX / 支付宝 CSV，单个不超过 5 MiB、合计不超过 8 MiB。文件只发送到当前服务器。")
                .font(.footnote).foregroundStyle(.secondary)
            if !store.terminal && (store.batchID == nil || !store.originalsAvailable) {
                Button(store.batchID == nil ? "选择文件并解析" : "重新附加本批次原文件") { openFiles() }
                    .disabled(controlsLocked)
            }
            ForEach(store.batch["files"].arrayValue ?? [], id: \.batchFileIdentity) { file in
                VStack(alignment: .leading, spacing: 6) {
                    Text(file["fileName"].stringValue ?? "文件").font(.subheadline.weight(.medium))
                    Text(file["parseStatus"].stringValue == "ok" ? "解析成功" : "解析未完成").font(.caption).foregroundStyle(.secondary)
                    if file["parseStatus"].stringValue != "ok" { Text("请核对格式或替换原文件。").font(.footnote).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5)) }
                    if !store.terminal, store.originalsAvailable, let index = file["fileIndex"].intValue {
                        HStack {
                            Button { openFiles(replacing: index) } label: {
                                Text("替换文件").frame(minWidth: 80, minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.borderless)
                            if (store.batch["files"].arrayValue?.count ?? 0) > 1 {
                                Button(role: .destructive) {
                                    guard !controlsLocked else { return }; removeIndex = index
                                } label: {
                                    Text("移除").frame(minWidth: 64, minHeight: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                            }
                        }.disabled(controlsLocked)
                    }
                }
            }
        }
    }
    private var overview: some View {
        Section("批次状态") {
            Text(statusTitle)
            AssistantPreviewValues(value: store.batch["summary"])
            if let message = store.batch["analysis"]["message"].stringValue { Text(message).font(.footnote).foregroundStyle(.secondary) }
            Button("刷新批次与进度") { refresh = UUID() }.disabled(operationPending)
            if !store.terminal {
                Button(store.analysisRunning ? "AI 正在分析" : "用 AI 分析分类建议") {
                    perform { await store.analyse(); refresh = UUID() }
                }.disabled(controlsLocked || !store.originalsAvailable || store.analysisRunning)
                Text("AI 分析只提供建议；每次点击才会调用模型，仍需你选中并确认导入。").font(.footnote).foregroundStyle(.secondary)
                Button("取消批次", role: .destructive) { confirmCancel = true }
                    .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                    .disabled(!store.canCancel || operationPending)
            } else {
                Button("开始新的导入") { guard !operationPending else { return }; store.startNew() }.disabled(operationPending)
            }
            if !store.originalsAvailable && !store.terminal && !store.uncertain { Text("请附加全部原文件后进行分析、文件变更或最终确认。").font(.footnote).foregroundStyle(.secondary) }
        }
    }
    private var statusTitle: String {
        if store.uncertain { return "导入结果待核对" }
        switch store.batch["status"].stringValue {
        case "confirmed": return "已导入"
        case "cancelled": return "已取消"
        case "expired": return "批次已过期"
        case "failed": return "批次未完成"
        case "reviewed": return "预览已生成，等待确认"
        default: return store.analysisRunning ? "正在分析建议" : "待核对"
        }
    }
    @ViewBuilder private var categorySection: some View {
        let suggestions = store.categories["items"].arrayValue ?? []
        if !suggestions.isEmpty {
            Section("新分类建议 · 需明确批准") {
                ForEach(suggestions, id: \.suggestionIdentity) { suggestion in
                    if let id = suggestion["suggestionId"].stringValue {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(suggestion["name"].stringValue ?? "分类建议", isOn: Binding(
                                get: { store.approved[id] != nil }, set: { guard !controlsLocked else { return }; store.approve(suggestion, on: $0) }))
                            if let approved = store.approved[id] {
                                TextField("分类名称", text: Binding(get: { store.approved[id]?["name"].stringValue ?? "" },
                                    set: { guard !controlsLocked else { return }; store.editApproval(id, key: "name", value: .string($0)) }))
                                Picker("创建或复用", selection: Binding(get: { store.approved[id]?["reuseCategoryId"].stringValue ?? "" },
                                    set: { guard !controlsLocked else { return }; store.editApproval(id, key: "reuseCategoryId", value: $0.isEmpty ? .null : .string($0)) })) {
                                    Text("创建此新分类").tag("")
                                    ForEach(leafCategories(type: approved["type"].intValue), id: \.categoryIdentity) { category in
                                        Text(category["name"].stringValue ?? "").tag(category["id"].stringValue ?? "")
                                    }
                                }
                            }
                        }.disabled(controlsLocked)
                    }
                }
            }
        }
    }
    private func leafCategories(type: Int64?) -> [JSONValue] {
        let all = store.categories["categories"].arrayValue ?? []
        return all.filter { item in
            item["type"].intValue == type && !all.contains { $0["parentId"].stringValue == item["id"].stringValue }
        }
    }
    @ViewBuilder private func batchRowSummary(_ row: JSONValue) -> some View {
        let details = VStack(alignment: .leading, spacing: 4) {
            Text(row["dateLabel"].stringValue ?? "日期未提供").font(.caption).foregroundStyle(.secondary)
            Text(row["note"].stringValue ?? "").lineLimit(3)
        }
        if let cents = row["amountCents"].intValue {
            let income = row["isRefund"].boolValue == true || row["type"].intValue == 1
            let amount = Text(LedgerFormat.wrappingMoney(cents)).monospacedDigit()
                .foregroundStyle(income ? palette.incomeTint : palette.expenseTint)
                .accessibilityLabel((income ? "收入" : "支出") + LedgerFormat.money(cents))
                .privacySensitive()
            ViewThatFits(in: .horizontal) {
                HStack { details; Spacer(minLength: 8); amount.fixedSize() }
                VStack(alignment: .leading, spacing: 6) {
                    details
                    amount.fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            details
        }
    }

    @ViewBuilder private func batchRow(_ row: JSONValue) -> some View {
        if let id = row["itemId"].stringValue {
            VStack(alignment: .leading, spacing: 9) {
                batchRowSummary(row)
                if row["isRefund"].boolValue == true { Label("退款计入收入", systemImage: "arrow.uturn.backward").font(.caption) }
                if row["existing"].boolValue == true { Text("已导入，不能重复选择").font(.caption).foregroundStyle(.secondary) }
                else if row["ignored"].boolValue == true { Text(row["ignoreReason"].stringValue ?? "已被规则忽略").font(.caption).foregroundStyle(.secondary) }
                else {
                    Toggle(row["conflictGroup"].stringValue == nil ? "选择此记录" : "本冲突组仅采用此记录",
                           isOn: Binding(get: { store.selected.contains(id) }, set: { guard !controlsLocked else { return }; store.toggle(row, on: $0) }))
                        .disabled(controlsLocked)
                }
                if row["possibleDuplicate"].boolValue == true || row["conflictGroup"].stringValue != nil {
                    Button {
                        guard !controlsLocked else { return }; duplicateRow = NativeDuplicateSelection(row: row)
                    } label: {
                        Text("对比来源与现有账单")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(controlsLocked)
                }
                DisclosureGroup("来源与完整备注") {
                    Text(row["note"].stringValue ?? "").textSelection(.enabled)
                    AssistantPreviewValues(value: row["sources"])
                    if let warning = row["refundWarning"].stringValue { Text(warning).font(.footnote) }
                }
                if store.selected.contains(id) {
                    let recommended = store.recommendedAssignment(for: row)
                    Picker("分类", selection: Binding(get: { store.assignment(id) }, set: { guard !controlsLocked else { return }; store.setAssignment(id, value: $0) })) {
                        Text(store.defaultCategoryTitle(for: row)).tag("")
                        ForEach(leafCategories(type: row["type"].intValue), id: \.categoryIdentity) { category in
                            let key = category.categoryIdentity
                            Text((recommended == key ? "AI 建议 · " : "") + (category["name"].stringValue ?? "")).tag(key)
                        }
                        ForEach((store.categories["items"].arrayValue ?? []).filter { $0["type"] == row["type"] }, id: \.suggestionIdentity) { suggestion in
                            let key = "suggestion:" + suggestion.suggestionIdentity
                            let name = store.approved[suggestion.suggestionIdentity]?["name"].stringValue ?? suggestion["name"].stringValue ?? ""
                            Text((recommended == key ? "AI 建议 · 新分类 · " : "新分类 · ") + name).tag(key)
                        }
                    }.disabled(controlsLocked)
                    TextField("修改备注（留空表示清空）", text: Binding(get: { store.notes[id] ?? row["note"].stringValue ?? "" },
                        set: { guard !controlsLocked else { return }; store.setNote(id, note: $0) }), axis: .vertical).disabled(controlsLocked)
                    Text(store.notes[id] == nil ? "未修改时保留原始完整备注。" : "修改后的备注最多 200 字，最终预览会显示实际写入内容。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 7)
        }
    }
}

private extension JSONValue {
    var batchRowIdentity: String { self["itemId"].stringValue ?? "" }
    var batchFileIdentity: String { self["fileIndex"].intValue.map(String.init) ?? "" }
    var categoryIdentity: String { self["id"].stringValue ?? "" }
    var suggestionIdentity: String { self["suggestionId"].stringValue ?? "" }
}

private struct NativeDuplicateSelection: Identifiable {
    let row: JSONValue
    var id: String { row["itemId"].stringValue ?? "" }
}

@MainActor private struct NativeDuplicateComparisonView: View {
    @ObservedObject var store: NativeBatchImportStore
    let row: JSONValue
    @Environment(\.dismiss) private var dismiss
    @State private var pages: [JSONValue] = []
    @State private var cursor: String?
    @State private var busy = false
    @State private var error: String?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }
    var body: some View {
        List {
            Group {
                Section("待导入记录") { AssistantPreviewValues(value: row) }
                ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                    Section("服务器比对") { AssistantPreviewValues(value: page) }
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5)) }
                if cursor != nil { Button("加载更多对比") { Task { await load() } }.disabled(busy || !store.editable) }
            }.jizhangThemedRow().buttonStyle(.borderless)
                .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }.jizhangThemedList().navigationTitle("重复与冲突对比")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
            .task { await load() }
    }
    private func load() async {
        guard !busy, store.editable else { return }; busy = true; error = nil; defer { busy = false }
        do {
            let page = try await store.duplicates(row, cursor: cursor)
            try Task.checkCancellation(); pages.append(page); cursor = page["nextCursor"].stringValue
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

@MainActor private struct NativeImportReviewSummary: View {
    let value: JSONValue
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let count = value["selected"].intValue { Text("确认将导入 \(count) 条").font(.headline) }
            if let expense = value["expenseCents"].intValue { LabeledContent("支出", value: LedgerFormat.money(expense)) }
            if let income = value["incomeCents"].intValue { LabeledContent("收入（含退款）", value: LedgerFormat.money(income)) }
            if let refund = value["refundIncomeCents"].intValue { LabeledContent("其中退款收入", value: LedgerFormat.money(refund)) }
            DisclosureGroup("逐条查看最终分类、备注与范围") { AssistantPreviewValues(value: value) }
        }
    }
}
