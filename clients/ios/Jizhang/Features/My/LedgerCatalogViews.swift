import SwiftUI
import Combine

@MainActor struct LedgerCategoriesView: View {
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "分类", path: "/categories") { (category: LedgerCategory, metadata) in
            NavigationLink {
                BillsView(api: api, initialQuery: LedgerBillQuery(categoryId: category.id))
            } label: {
                LedgerCatalogRow(title: category.name,
                                 subtitle: (category.type == 1 ? "收入" : "支出") + (category.parentId.map { " · " + metadata.categoryName($0) } ?? ""),
                                 symbol: category.type == 1 ? "arrow.down.left" : "square.grid.2x2",
                                 kind: LedgerBillKind(rawValue: category.type))
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
    }
}

@MainActor struct LedgerTagsView: View {
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "标签", path: "/tags/hierarchy", needsMetadata: false,
                       footer: "标签可用于标记和筛选账单。旧模板名称保留在标签目录中；原有分类和历史分配不变。") { (tag: LedgerTag, _) in
            NavigationLink { BillsView(api: api, initialQuery: LedgerBillQuery(tag: tag.name)) } label: {
                LedgerCatalogRow(title: tag.name, subtitle: "记录标签", symbol: "tag", detail: "\(tag.count) 笔")
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
    }
}

@MainActor struct LedgerSalariesView: View {
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "工资记录", path: "/salaries", footer: "按服务端提供的最近 200 条记录展示。工资计入账户余额及收支趋势，不参与普通账单分类占比。") { (salary: LedgerSalary, metadata) in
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
                if let grant = salary.fundGrant {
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
                if !salary.allocations.isEmpty {
                    Section("旧分类分配记录") {
                        ForEach(salary.allocations) { allocation in
                            LedgerFieldRow(title: (refreshedMetadata.value ?? metadata).categoryName(allocation.categoryId), value: LedgerFormat.money(allocation.amountCents))
                        }
                    }.jizhangThemedRow()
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
    private func load() async { await resource.load { try await api.request("/salaries/" + LedgerURL.segment(salaryID)) } }
}

@MainActor struct LedgerRecurringView: View {
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "周期账单", path: "/recurring/rules", footer: "展示已有规则及服务端计算的到期时间。本页不会生成或确认账单。") { (rule: LedgerRecurringRule, metadata) in
            NavigationLink {
                LedgerLiveDetail(api: api, initial: rule, metadata: metadata, source: .list("/recurring/rules")) { rule, metadata in
                    List {
                        Section {
                            LedgerFieldRow(title: "名称", value: rule.name)
                            LedgerFieldRow(title: "状态", value: rule.enabled ? "已启用" : "已停用")
                            LedgerFieldRow(title: "收支类型", value: rule.type.title)
                            LedgerFieldRow(title: "金额", value: LedgerFormat.money(rule.amountCents))
                            LedgerFieldRow(title: "分类", value: metadata.categoryName(rule.categoryId))
                            LedgerFieldRow(title: "账户", value: metadata.accountName(rule.accountId))
                        }
                        .jizhangThemedRow()
                        Section("周期") {
                            LedgerFieldRow(title: "频率", value: rule.frequency.title)
                            LedgerFieldRow(title: "起始日期", value: LedgerFormat.date(rule.anchorDate))
                            LedgerFieldRow(title: "下次到期", value: LedgerFormat.date(rule.nextDueDate))
                            if rule.hasOlderDue {
                                Text("还有更早的到期记录待处理；可到「待确认账单」查看已生成的记录。")
                                    .font(.footnote).foregroundStyle(palette.readableTint(palette.warningTint, minimumContrast: 4.5))
                            }
                        }.jizhangThemedRow()
                    }.jizhangThemedList().navigationTitle(rule.name).navigationBarTitleDisplayMode(.inline)
                }.background(palette.canvas)
            } label: {
                LedgerCatalogRow(title: rule.name, subtitle: rule.frequency.title + " · " + (rule.enabled ? LedgerFormat.date(rule.nextDueDate) + " 到期" : "已停用"), symbol: "repeat", detail: LedgerFormat.money(rule.amountCents), kind: rule.type)
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
    }
}

@MainActor struct LedgerPendingView: View {
    let api: APIClient
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    var body: some View {
        LedgerReadList(api: api, title: "待确认账单", path: "/recurring/pending", footer: "这些记录尚未记入账本。本页仅展示明细；确认、忽略与补生成暂未在 iOS 开放。") { (pending: LedgerPendingOccurrence, metadata) in
            NavigationLink {
                LedgerLiveDetail(api: api, initial: pending, metadata: metadata, source: .list("/recurring/pending")) { pending, metadata in
                    List {
                        Section {
                            LedgerFieldRow(title: "收支类型", value: pending.type.title)
                            LedgerFieldRow(title: "金额", value: LedgerFormat.money(pending.amountCents))
                            LedgerFieldRow(title: "计划日期", value: LedgerFormat.date(pending.plannedDate))
                            LedgerFieldRow(title: "分类", value: metadata.categoryName(pending.categoryId))
                            LedgerFieldRow(title: "账户", value: metadata.accountName(pending.accountId))
                            LedgerFieldRow(title: "备注", value: pending.note.isEmpty ? "无" : pending.note)
                        }
                        .jizhangThemedRow()
                        Section { Text("待确认记录不会自动加入账户余额或收支统计。").font(.footnote).foregroundStyle(.secondary) }
                            .jizhangThemedRow()
                    }.jizhangThemedList().navigationTitle("待确认明细").navigationBarTitleDisplayMode(.inline)
                }.background(palette.canvas)
            } label: {
                LedgerCatalogRow(title: pending.note.isEmpty ? metadata.categoryName(pending.categoryId) : pending.note,
                                 subtitle: LedgerFormat.date(pending.plannedDate) + " · " + pending.type.title,
                                 symbol: "clock", detail: LedgerFormat.money(pending.amountCents), kind: pending.type)
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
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
