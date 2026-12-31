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
    @ObservedObject var api: APIClient
    @StateObject private var store = LedgerEntriesStore()
    @State private var selectedBill: LedgerBillSelection?
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }
    private var query: LedgerEntriesQuery { .init(bills: LedgerBillQuery(), filter: .salary) }
    private var readKey: LedgerEntriesStore.ReadKey { .init(identity: api.identity, revision: api.ledgerRevision, query: query) }

    var body: some View {
        List {
            if let error = store.error {
                LedgerErrorView(message: error, showingPrevious: store.first != nil) { Task { await store.reload(api: api, query: query) } }
            }
            if store.loading && store.first == nil { LedgerLoadingView() }
            if store.first != nil && store.items.isEmpty { LedgerEmptyView(title: "暂无工资记录") }
            ForEach(store.items) { entry in
                if case .salary(let account) = entry.destination {
                    NavigationLink { LedgerSalaryDetailView(api: api, salaryID: entry.id.record, metadata: store.metadata) } label: {
                        salaryRow(entry, account: account)
                    }
                } else if case .bill(_, let account) = entry.destination {
                    Button { selectedBill = LedgerBillSelection(id: entry.id.record) } label: { salaryRow(entry, account: account) }
                        .buttonStyle(.plain)
                }
            }
            if store.hasMore && store.error == nil {
                Button("加载更多工资") { Task { await store.next(api: api, query: query) } }.disabled(store.loading)
            }
            Section {
                Text("包含独立工资和「记一笔」中工资分类的收入。退款优先按退款识别，普通收入不计为工资。历史误记可在工资详情中更正。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .jizhangThemedList().navigationTitle("工资记录").navigationBarTitleDisplayMode(.inline)
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .ledgerBillDetail(api: api, selection: $selectedBill, metadata: store.metadata)
        .task(id: readKey) { await store.reload(api: api, query: query, force: false) }
        .refreshable { await store.reload(api: api, query: query) }
    }

    private func salaryRow(_ entry: LedgerEntry, account: String) -> some View {
        LedgerCatalogRow(title: entry.note.isEmpty ? "工资收入" : entry.note,
            subtitle: LedgerFormat.date(entry.date) + " · " + store.metadata.accountName(account),
            symbol: "banknote", detail: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(entry.amountCents), kind: .income)
    }
}

@MainActor struct LedgerSalaryDetailView: View {
    let api: APIClient
    let salaryID: String
    let metadata: LedgerMetadata
    @StateObject private var resource = LedgerResource<LedgerSalaryDetail>()
    @StateObject private var refreshedMetadata = LedgerResource<LedgerMetadata>()
    @State private var correcting = false
    @State private var corrected = false
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        List {
            if corrected {
                Text("已更正为收入账单，可返回账单查看。金额、账户和原有分配已保留。")
            } else if let salary = resource.value {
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
                if salary.correctionSnapshot != nil && (salary.fundGrant == nil ||
                    (salary.individualGrant != nil && salary.fundGrant?.status == "active")) {
                    Section {
                        Button("更正为普通收入或退款") { correcting = true }
                    } footer: {
                        Text("旧版「新增收入」可能把普通收入或退款记成工资。确认更正后移到对应账单，保持到账金额和已确认比例；退款需关联原支出。")
                    }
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
            .sheet(isPresented: $correcting) {
                if let salary = resource.value {
                    LedgerTransactionEditor(api: api, correctingSalary: salary) { corrected = true; correcting = false }
                }
            }
            .task { await load() }.refreshable { await load() }
            .onReceive(api.$ledgerRevision.dropFirst()) { _ in
                Task {
                    await load()
                    await refreshedMetadata.load { try await LedgerMetadata.load(api: api) }
                }
            }
    }
    private func load() async {
        guard !corrected else { return }
        await resource.load {
            let salary: LedgerSalaryDetail = try await api.request("/salaries/" + LedgerURL.segment(salaryID))
            guard salary.id == salaryID else { throw LedgerDataError.invalidResponse }
            return salary
        }
    }
}

@MainActor struct LedgerTransfersView: View {
    let api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @EnvironmentObject private var mutation: LedgerTransferMutation
    @State private var creating = false
    @State private var checking = false
    @State private var confirmingRemoval = false

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "账户转账", path: "/transfers", paginated: true, footer: "转账改变两个账户的余额，不计入收入或支出。") { (transfer: LedgerTransfer, metadata) in
            NavigationLink {
                LedgerTransferDetailView(api: api, initial: transfer, metadata: metadata, mutation: mutation)
            } label: {
                LedgerCatalogRow(title: metadata.accountName(transfer.fromAccountId) + " → " + metadata.accountName(transfer.toAccountId),
                                 subtitle: LedgerFormat.date(transfer.date), symbol: "arrow.left.arrow.right", detail: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(transfer.amountCents))
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { creating = true } label: { Label("新建转账", systemImage: "plus") }
                    .accessibilityLabel("新建账户转账")
                    .disabled(mutation.locked)
            }
        }
        .onAppear { mutation.restore() }
        .safeAreaInset(edge: .bottom) {
            if mutation.storageUnavailable {
                VStack {
                    Text(mutation.notice ?? "无法读取待核对的转账。").font(.footnote)
                    Button("重新读取") { mutation.restore() }
                    if mutation.unreadableRecord {
                        Button("我已核对列表和余额") { confirmingRemoval = true }
                            .confirmationDialog("清除无法读取的本机记录？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                                Button("已核对，清除本机记录", role: .destructive) {
                                    mutation.acknowledgeUnreadableRecord(api: api)
                                }
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text("这会清除本机转账草稿和待核对记录，无法再用原编号核对。此操作不会撤销或重新提交转账。")
                            }
                    }
                }.frame(maxWidth: .infinity).padding().background(.regularMaterial)
            } else if api.offlineBills?.transfers === mutation,
                      mutation.pending == nil || mutation.pending?.offline != nil {
                LedgerOfflineTransfersLink(api: api, mutation: mutation)
                    .padding(.horizontal)
                    .background(.regularMaterial)
            } else if mutation.pending != nil {
                Button { checking = true } label: {
                    Label("有一笔转账待核对", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .disabled(mutation.busy)
                .background(.regularMaterial)
                .accessibilityIdentifier("transfers.checkPending")
            }
        }
        .sheet(isPresented: $checking) {
            NavigationStack {
                List {
                    LedgerTransferRecovery(api: api, mutation: mutation, allowManualCheck: true) { checking = false }
                        .jizhangThemedRow()
                }
                .jizhangThemedList()
                .navigationTitle("核对转账").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { checking = false }.disabled(mutation.busy)
                    }
                }
            }
            .interactiveDismissDisabled(mutation.busy)
        }
        .sheet(isPresented: $creating) {
            LedgerTransferEditor(api: api, mutation: mutation, onSaved: { creating = false })
        }
    }
}

@MainActor struct LedgerTransferDetailView: View {
    let api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    let initial: LedgerTransfer
    let metadata: LedgerMetadata
    @Environment(\.dismiss) private var dismiss
    @State private var editing: LedgerTransfer?
    @State private var confirmingDelete = false
    @ObservedObject var mutation: LedgerTransferMutation
    @State private var deleteError: String?

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerLiveDetail(api: api, initial: initial, metadata: metadata,
                         source: .item("/transfers/" + LedgerURL.segment(initial.id))) { transfer, metadata in
            List {
                if mutation.pending?.action == .delete(transfer.id) {
                    LedgerTransferRecovery(api: api, mutation: mutation) { dismiss() }
                        .jizhangThemedRow()
                } else {
                    Section {
                        LedgerFieldRow(title: "转出账户", value: metadata.accountName(transfer.fromAccountId))
                        LedgerFieldRow(title: "转入账户", value: metadata.accountName(transfer.toAccountId))
                        LedgerFieldRow(title: "金额", value: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(transfer.amountCents))
                        LedgerFieldRow(title: "日期", value: LedgerFormat.date(transfer.date, time: true))
                        LedgerFieldRow(title: "备注", value: privacy.isBalanceHidden ? "已隐藏" : (transfer.note.isEmpty ? "无" : transfer.note))
                    }
                    .jizhangThemedRow()
                    if let deleteError {
                        Section {
                            Text(deleteError).font(.footnote).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                        }.jizhangThemedRow()
                    }
                    Section {
                        if transfer.installmentLinked == true {
                            Text("这笔转账已用于分期还款。请先取消关联的分期计划，再修改或删除。").font(.footnote)
                        } else {
                            Button(role: .destructive) { confirmingDelete = true } label: {
                                HStack {
                                    Spacer()
                                    if mutation.busy { ProgressView() } else { Text("删除这笔转账") }
                                    Spacer()
                                }
                            }.disabled(mutation.locked).buttonStyle(.borderless).frame(minHeight: 44)
                                .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                        }
                    }.jizhangThemedRow()
                }
            }
            .jizhangThemedList()
            .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
            .navigationTitle("转账详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { editing = transfer }.disabled(mutation.locked || transfer.installmentLinked == true)
                }
            }
            .confirmationDialog("删除这笔转账？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) { remove(transfer, metadata: metadata) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后这笔转账不再影响两个账户的余额。转账没有回收站。")
            }
            .sheet(item: $editing) { current in
                LedgerTransferEditor(api: api, mutation: mutation, transfer: current, onSaved: { editing = nil })
            }
        }.background(palette.canvas)
    }

    private func remove(_ transfer: LedgerTransfer, metadata: LedgerMetadata) {
        guard !mutation.locked else { return }
        deleteError = nil
        let names = metadata.accountName(transfer.fromAccountId) + " → " + metadata.accountName(transfer.toAccountId)
        Task {
            if await mutation.submit(.delete(transfer.id), fields: LedgerTransferFields(transfer),
                                     accountNames: names, api: api) {
                dismiss()
            } else if mutation.pending == nil {
                deleteError = mutation.notice
            }
        }
    }
}

@MainActor struct LedgerTransferRecovery: View {
    let api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @ObservedObject var mutation: LedgerTransferMutation
    var allowManualCheck = false
    let onResolved: () -> Void
    @State private var confirmingManualCheck = false
    @State private var cancelling: UUID?
    @State private var problem: String?

    var body: some View {
        if let write = mutation.pending {
            Section((write.queued ? "待同步 · " : "结果未明 · ") + write.action.title) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(write.accountNames).font(.headline)
                    if privacy.isBalanceHidden {
                        Text("••••").accessibilityLabel("金额已隐藏")
                    } else {
                        Text(LedgerFormat.wrappingMoney(write.fields.amountCents)).monospacedDigit()
                        if !write.fields.note.isEmpty { Text(write.fields.note).font(.subheadline) }
                    }
                    Text(LedgerFormat.date(write.fields.date, time: true)).font(.subheadline)
                }.privacySensitive()
                if mutation.busy {
                    ProgressView("正在确认结果…")
                } else if write.queued {
                    Text(problem ?? mutation.notice ?? "尚未发送。前台联网后会自动同步。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("立即同步") { check(retry: false) }
                    Button("取消同步并移除", role: .destructive) { cancelling = write.id }
                        .confirmationDialog("取消这笔尚未发送的转账？", isPresented: Binding(
                            get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }
                        ), titleVisibility: .visible, presenting: cancelling) { id in
                            Button("确认取消同步", role: .destructive) {
                                do { try mutation.removeLocal(id, api: api); onResolved() }
                                catch { problem = error.localizedDescription }
                            }
                        }
                } else {
                    Text(mutation.notice ?? "上次提交的结果尚未确认。请先核对回执。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("核对回执") { check(retry: false) }
                        .accessibilityIdentifier("transfer.reconcile")
                    if mutation.canRetry {
                        Button(write.action.method == "DELETE" ? "用原编号重试删除" : "用原编号重试",
                               role: write.action.method == "DELETE" ? .destructive : nil) { check(retry: true) }
                            .accessibilityIdentifier("transfer.retry")
                    }
                    if allowManualCheck {
                        Button("我已核对列表和余额") { confirmingManualCheck = true }
                            .confirmationDialog("清除这条待核对记录？", isPresented: $confirmingManualCheck, titleVisibility: .visible) {
                                Button("已核对，清除本机记录", role: .destructive) {
                                    mutation.acknowledgeManualCheck(api: api)
                                    if mutation.pending == nil { onResolved() }
                                }
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text("这只会移除本机的核对记录，不会撤销或重新提交转账。未确认结果前再次转账可能重复记账。")
                            }
                    } else {
                        Text("也可以返回转账列表继续核对。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.borderless)
        }
    }

    private func check(retry: Bool) {
        Task {
            if await mutation.reconcile(api: api, retry: retry) { onResolved() }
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
