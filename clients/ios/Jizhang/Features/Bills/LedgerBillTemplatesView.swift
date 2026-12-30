import SwiftUI

@MainActor struct LedgerBillTemplatesView: View {
    let api: APIClient
    @ObservedObject var bills: LedgerOfflineBills
    @ObservedObject var store: LedgerTransactionEditorStore
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var naming = false
    @State private var replacing: LedgerBillTemplate?
    @State private var removing: LedgerBillTemplate?
    @State private var problem: String?
    @State private var savedName: String?

    private var palette: AppThemePalette { preset.palette(for: scheme) }

    var body: some View {
        NavigationStack {
            List {
                if bills.current(api) && store.canUseTemplates(api: api) {
                    actions
                    if bills.templates.isEmpty && problem == nil {
                        LedgerEmptyView(title: "还没有常用模板", message: "先在记账页填好常用的分类和账户。金额可以留空，每次套用后再填。",
                                        symbol: "doc.on.doc").jizhangThemedRow()
                    } else if !bills.templates.isEmpty {
                        Section {
                            ForEach(bills.templates) { item in
                                row(item).jizhangThemedRow()
                            }
                        } header: {
                            Text("点选模板填入记账页")
                        } footer: {
                            Text("套用会保留当前日期和时间。回到记账页后可以修改或撤销，确认前不会入账。")
                        }
                    }
                } else {
                    Text(LedgerTemplateError.changed.localizedDescription).jizhangThemedRow()
                }
            }
            .jizhangThemedList()
            .navigationTitle("常用模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { perform { try bills.loadTemplates(api: api) } }
            .alert(replacing == nil ? "存为常用模板" : "用当前填写更新模板？", isPresented: $naming) {
                TextField("模板名称", text: $name)
                Button("取消", role: .cancel) {}
                Button(replacing == nil ? "存为模板" : "确认更新") {
                    perform {
                        try store.saveTemplate(named: name, replacing: replacing, api: api)
                        savedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
            } message: {
                Text("仅在本机保存收支方向、分类、账户、金额、用途、标签和备注。")
            }
            .confirmationDialog("删除这份模板？", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { item in
                Button("删除模板", role: .destructive) {
                    perform { try bills.changeTemplate(item, to: nil, api: api) }
                }
            } message: { _ in
                Text("已填内容、草稿和账单都会保留。")
            }
        }
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
    }

    private var actions: some View {
        Section {
            Button {
                replacing = nil
                name = ""
                naming = true
            } label: {
                Label("将当前填写存为模板", systemImage: "plus.circle.fill")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("ledger.templates.create")
            .jizhangThemedRow()
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(palette.destructiveText).jizhangThemedRow()
            } else if let savedName {
                Label("已保存「\(savedName)」", systemImage: "checkmark.circle")
                    .font(.footnote).jizhangThemedRow()
            }
        } footer: {
            Text("模板仅保存在本机的当前账号下，用于填写普通收支。")
        }
    }

    private func row(_ item: LedgerBillTemplate) -> some View {
        let category = item.category(in: store.metadata)
        let account = item.account(in: store.metadata)
        return HStack(alignment: .top, spacing: 4) {
            Button {
                perform {
                    try store.applyTemplate(item, api: api)
                    dismiss()
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Label(item.name, systemImage: LedgerCategoryVisuals.symbol(
                        icon: category?.icon, type: item.type, categoryName: category?.name
                    ))
                    .font(.headline)
                    Text([item.type.title, category?.name ?? "需重选分类", account?.name ?? "需重选账户"]
                        .joined(separator: " · ")).font(.subheadline)
                        .foregroundStyle(category == nil || account == nil
                            ? palette.readableTint(palette.warningTint, on: palette.cardSurface, minimumContrast: 4.5)
                            : Color.secondary)
                    if privacy.isBalanceHidden {
                        Text("••••").accessibilityLabel("金额、标签和备注已隐藏")
                    } else {
                        Text(item.amountCents.map(LedgerFormat.wrappingMoney) ?? "金额待填写")
                            .font(.body.weight(.semibold)).monospacedDigit()
                        if !item.note.isEmpty { Text(item.note).lineLimit(2) }
                        if !item.tags.isEmpty {
                            Label(item.tags.joined(separator: " · "), systemImage: "tag")
                                .font(.footnote).lineLimit(2)
                        }
                    }
                    if let purpose = item.purpose {
                        Label(purpose.title, systemImage: purpose.symbol).font(.footnote)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("套用到当前记账页")
            Menu {
                Button {
                    replacing = item
                    name = item.name
                    naming = true
                } label: { Label("用当前填写更新", systemImage: "arrow.triangle.2.circlepath") }
                Button(role: .destructive) { removing = item } label: { Label("删除模板", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("管理模板「\(item.name)」")
        }
    }

    private func perform(_ work: () throws -> Void) {
        problem = nil
        savedName = nil
        do { try work() }
        catch { problem = error.localizedDescription }
    }
}
