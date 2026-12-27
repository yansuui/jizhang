import SwiftUI
import Combine

@MainActor struct LedgerCategoriesView: View {
    let api: APIClient
    @State private var draft: LedgerCatalogDraft?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "分类", path: "/categories",
                       onCreate: { draft = LedgerCatalogDraft(categories: $0) }) { (category: LedgerCategory, metadata) in
            NavigationLink {
                BillsView(api: api, initialQuery: LedgerBillQuery(categoryId: category.id))
            } label: {
                LedgerCatalogRow(title: category.name,
                                 subtitle: (category.type == 1 ? "收入" : "支出") + (category.parentId.map { " · " + metadata.categoryName($0) } ?? ""),
                                 symbol: category.type == 1 ? "arrow.down.left" : "square.grid.2x2",
                                 kind: LedgerBillKind(rawValue: category.type))
            }
        }
        .sheet(item: $draft) { LedgerCatalogEditor(api: api, draft: $0) }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .id(api.identity)
    }
}

@MainActor struct LedgerTagsView: View {
    let api: APIClient
    @State private var draft: LedgerCatalogDraft?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "标签", path: "/tags/hierarchy", needsMetadata: false,
                       footer: "标签可用于标记和筛选账单。旧模板名称保留在标签目录中。",
                       onCreate: { draft = LedgerCatalogDraft(tags: $0) }) { (tag: LedgerTag, _) in
            NavigationLink { BillsView(api: api, initialQuery: LedgerBillQuery(tag: tag.name)) } label: {
                LedgerCatalogRow(title: tag.name, subtitle: tag.parentId == nil ? "一级标签" : "二级标签",
                                 symbol: "tag", detail: "\(tag.count) 笔")
            }
        }
        .sheet(item: $draft) { LedgerCatalogEditor(api: api, draft: $0) }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .id(api.identity)
    }
}

@MainActor private struct LedgerCatalogEditor: View {
    let api: APIClient
    @State var draft: LedgerCatalogDraft
    @State private var saving = false
    @State private var needsVerification = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if draft.kind == .category {
                        Picker("收支类型", selection: $draft.direction) {
                            Text("支出").tag(LedgerBillKind.expense)
                            Text("收入").tag(LedgerBillKind.income)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: draft.direction) { _, _ in draft.parentID = "" }
                    }
                    TextField(draft.kind.rawValue + "名称", text: $draft.name)
                    if draft.allowsParent && !draft.parents.isEmpty {
                        Picker("上级" + draft.kind.rawValue, selection: $draft.parentID) {
                            Text("无").tag("")
                            ForEach(draft.parents) { Text($0.name).tag($0.id) }
                        }
                    }
                } footer: {
                    if !draft.name.isEmpty, let message = draft.validationMessage {
                        Text(message)
                    } else if draft.kind == .category && !draft.parentID.isEmpty {
                        Text("新增后，上级分类只用于分组。记账时请选择子分类。")
                    }
                }
                .jizhangThemedRow()
                if let errorMessage {
                    Text(errorMessage).font(.footnote).jizhangThemedRow()
                }
            }
            .disabled(saving || needsVerification)
            .jizhangThemedList()
            .navigationTitle("新增" + draft.kind.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(needsVerification ? "关闭" : "取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(saving || needsVerification || draft.body == nil)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard !saving, !needsVerification, draft.validationMessage == nil else { return }
        saving = true
        errorMessage = nil
        do {
            try await draft.create(api: api)
            dismiss()
        } catch let error as APIError where error.isDefinitiveWriteRejection {
            saving = false
            errorMessage = draft.kind == .tag && error.status == 409 ? "已有同名标签，请换个名称。" : error.localizedDescription
        } catch {
            saving = false
            needsVerification = true
            api.notifyLedgerChanged()
            errorMessage = "保存结果尚未确认，请关闭后刷新列表，核对是否已经添加。"
        }
    }
}

@MainActor struct LedgerSalariesView: View {
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "工资记录", path: "/salaries", footer: "这里仅显示最近 200 笔工资。普通收入和退款请在「账单」中查看。") { (salary: LedgerSalary, metadata) in
            NavigationLink { LedgerSalaryDetailView(api: api, salaryID: salary.id, metadata: metadata) } label: {
                LedgerCatalogRow(title: salary.note.isEmpty ? "工资收入" : salary.note,
                                 subtitle: LedgerFormat.date(salary.date) + " · " + metadata.accountName(salary.accountId),
                                 symbol: "banknote", detail: LedgerFormat.money(salary.amountCents), kind: .income)
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
    }
}

@MainActor private struct LedgerSalaryDetailView: View {
    let api: APIClient
    let salaryID: String
    let metadata: LedgerMetadata
    @StateObject private var resource = LedgerResource<LedgerSalaryDetail>()
    @StateObject private var refreshedMetadata = LedgerResource<LedgerMetadata>()
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        List {
            if let salary = resource.value {
                Section("工资记录") {
                    LedgerFieldRow(title: "金额", value: LedgerFormat.money(salary.amountCents))
                    LedgerFieldRow(title: "账户", value: (refreshedMetadata.value ?? metadata).accountName(salary.accountId))
                    LedgerFieldRow(title: "日期", value: LedgerFormat.date(salary.date, time: true))
                    if !salary.note.isEmpty { LedgerFieldRow(title: "备注", value: salary.note) }
                }
                .jizhangThemedRow()
                if let grant = salary.individualGrant {
                    Section("确认时的四用途分配") {
                        if grant.status == "review-required" {
                            Label("这笔分配需要核对，金额仅作记录参考", systemImage: "exclamationmark.circle")
                                .font(.footnote).foregroundStyle(palette.readableTint(palette.warningTint, minimumContrast: 4.5))
                        }
                        ForEach(LedgerPurpose.allCases) { purpose in
                            LedgerFieldRow(title: purpose.title + " · " + LedgerFormat.ratio(bps: grant.ratiosBps[purpose]), value: LedgerFormat.money(grant.targets[purpose]))
                        }
                        Text("按工资确认时保存的分配记录展示，当前配置变化不会重算这笔工资。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.jizhangThemedRow()
                }
                if salary.fundGrant != nil && salary.individualGrant == nil {
                    Text("这笔工资没有独立的分配明细。请到「计划 → 分配与核对」查看分配记录。")
                        .font(.footnote).foregroundStyle(.secondary).jizhangThemedRow()
                }
            } else if resource.loading {
                LedgerLoadingView().listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let error = resource.error {
                LedgerErrorView(message: error, showingPrevious: resource.value != nil) { Task { await load() } }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let error = refreshedMetadata.error {
                LedgerErrorView(message: "账户和分类资料：" + error, showingPrevious: true) {
                    Task { await refreshedMetadata.load { try await LedgerMetadata.load(api: api) } }
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }.jizhangThemedList().navigationTitle("工资详情").navigationBarTitleDisplayMode(.inline)
            .task { await load() }.refreshable { await load() }
            .onReceive(api.$ledgerRevision.dropFirst()) { _ in
                Task {
                    await load()
                    await refreshedMetadata.load { try await LedgerMetadata.load(api: api) }
                }
            }
    }
    private func load() async {
        await resource.load {
            let salary: LedgerSalaryDetail = try await api.request("/salaries/" + LedgerURL.segment(salaryID))
            guard salary.id == salaryID else { throw LedgerDataError.invalidResponse }
            return salary
        }
    }
}

@MainActor struct LedgerTransfersView: View {
    let api: APIClient
    @State private var creating = false
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "账户转账", path: "/transfers", paginated: true, footer: "转账改变两个账户的余额，不计入收入或支出。") { (transfer: LedgerTransfer, metadata) in
            NavigationLink {
                LedgerTransferDetailView(api: api, initial: transfer, metadata: metadata)
            } label: {
                LedgerCatalogRow(title: metadata.accountName(transfer.fromAccountId) + " → " + metadata.accountName(transfer.toAccountId),
                                 subtitle: LedgerFormat.date(transfer.date), symbol: "arrow.left.arrow.right", detail: LedgerFormat.money(transfer.amountCents))
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { creating = true } label: { Label("新建转账", systemImage: "plus") }
                    .accessibilityLabel("新建账户转账")
            }
        }
        .sheet(isPresented: $creating) {
            LedgerTransferEditor(api: api, onSaved: { creating = false })
        }
    }
}

@MainActor private struct LedgerTransferDetailView: View {
    let api: APIClient
    let initial: LedgerTransfer
    let metadata: LedgerMetadata
    @Environment(\.dismiss) private var dismiss
    @State private var editing: LedgerTransfer?
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var deleteError: String?

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerLiveDetail(api: api, initial: initial, metadata: metadata,
                         source: .item("/transfers/" + LedgerURL.segment(initial.id))) { transfer, metadata in
            List {
                Section {
                    LedgerFieldRow(title: "转出账户", value: metadata.accountName(transfer.fromAccountId))
                    LedgerFieldRow(title: "转入账户", value: metadata.accountName(transfer.toAccountId))
                    LedgerFieldRow(title: "金额", value: LedgerFormat.money(transfer.amountCents))
                    LedgerFieldRow(title: "日期", value: LedgerFormat.date(transfer.date, time: true))
                    LedgerFieldRow(title: "备注", value: transfer.note.isEmpty ? "无" : transfer.note)
                }
                .jizhangThemedRow()
                if let deleteError {
                    Section {
                        Text(deleteError).font(.footnote).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                        Button("重试删除") { remove(transfer) }.font(.footnote).disabled(deleting)
                            .buttonStyle(.borderless).frame(minHeight: 44)
                    }.jizhangThemedRow()
                }
                Section {
                    Button(role: .destructive) { confirmingDelete = true } label: {
                        HStack {
                            Spacer()
                            if deleting { ProgressView() } else { Text("删除这笔转账") }
                            Spacer()
                        }
                    }.disabled(deleting).buttonStyle(.borderless).frame(minHeight: 44)
                        .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                }.jizhangThemedRow()
            }
            .jizhangThemedList()
            .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
            .navigationTitle("转账详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { editing = transfer }.disabled(deleting)
                }
            }
            .confirmationDialog("删除这笔转账？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) { remove(transfer) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后这笔转账不再影响两个账户的余额。转账没有回收站。")
            }
            .sheet(item: $editing) { current in
                LedgerTransferEditor(api: api, transfer: current, onSaved: { editing = nil })
            }
        }.background(palette.canvas)
    }

    private func remove(_ transfer: LedgerTransfer) {
        guard !deleting else { return }
        deleting = true
        deleteError = nil
        Task {
            defer { deleting = false }
            do {
                let _: EmptyResponse = try await api.request("/transfers/" + LedgerURL.segment(transfer.id), method: "DELETE")
                api.notifyLedgerChanged()
                dismiss()
            } catch let error as APIError where error.status == 404 {
                // A lost 204 response, or another client already deleted it: the row is gone.
                api.notifyLedgerChanged()
                dismiss()
            } catch {
                // Re-read either way: the revision reloads this detail and reports whether the row
                // still exists, which a blind retry cannot.
                api.notifyLedgerChanged()
                deleteError = "删除结果尚未确认：" + error.localizedDescription + " 已重新读取服务器，请以当前详情为准。"
            }
        }
    }
}

@MainActor struct LedgerTrashView: View {
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "回收站", path: "/trash", footer: "已删除账单不参与当前统计。恢复与永久删除暂未在 iOS 开放。") { (transaction: LedgerTransaction, metadata) in
            NavigationLink {
                LedgerLiveDetail(api: api, initial: transaction, metadata: metadata, source: .list("/trash")) { transaction, metadata in
                    ScrollView {
                        VStack(spacing: 18) {
                            Label("已删除的账单记录", systemImage: "trash").font(.subheadline).foregroundStyle(.secondary)
                            LedgerBillDetailContent(transaction: transaction, metadata: metadata)
                        }.padding(20)
                    }.background(palette.canvas)
                        .navigationTitle("回收站详情").navigationBarTitleDisplayMode(.inline)
                }.background(palette.canvas)
            } label: { LedgerTransactionRow(transaction: transaction, metadata: metadata) }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
    }
}
