import SwiftUI

@MainActor struct LedgerItemCostCard: View {
    let item: LedgerItem
    let hidden: Bool
    let editable: Bool
    let edit: (LedgerItemAction) -> Void

    var body: some View {
        LedgerCard {
            LedgerSectionHeading(title: "持有成本", subtitle: "只更新这件物品，不会新增收支或改变账户余额。")
            LedgerFieldRow(title: "购入日期", value: LedgerFormat.date(item.purchaseDate))
            if let end = item.closedDate { LedgerFieldRow(title: "结束日期", value: LedgerFormat.date(end)) }
            if hidden {
                Text("金额已隐藏。请先在首页显示金额，再核对或编辑成本。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                money("购入金额", item.purchasePriceCents)
                if let cost = item.cost {
                    money(cost.refundSource == .manual ? "手填退款" : "购入账单退款", cost.refundCents, missing: "待核对")
                    money("累计维修费", cost.repairCents)
                }
                if item.status == .sold { money("售出回收", item.salePriceCents) }
                Divider()
                money("净持有成本", item.netCostCents, missing: "暂不可计算")
                if let cost = item.cost {
                    Text(explanation(cost)).font(.footnote).foregroundStyle(.secondary)
                    valuation(cost)
                    if editable { actions }
                } else {
                    Text("当前服务端仅提供原有成本。请升级服务端后再设置折旧和维修费。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func money(_ title: String, _ amount: Int64?, missing: String = "未记录") -> some View {
        LedgerFieldRow(title: title, value: amount.map(LedgerFormat.wrappingMoney) ?? missing)
            .privacySensitive()
    }

    private func explanation(_ cost: LedgerItemCost) -> String {
        if cost.refundSource == .unavailable {
            return "购入账单或退款归属待核对。请检查原单、多件共用或退款分摊，暂不估算成本和价值。"
        }
        if item.purchasePriceCents == nil { return "缺少购入金额，暂不计算持有成本和估值。" }
        if item.status == .sold && item.salePriceCents == nil {
            return "售出回收未记录，暂不计算净成本和日均成本。"
        }
        let daily = item.heldDays == 0 ? "购入当天不计算日均成本。" : "日均成本按持有天数平摊，闲置也计入。"
        let net = (item.netCostCents ?? 0) < 0 ? "负数表示回收超过实际投入。" : ""
        return "购入金额减退款，加维修费，再减售出回收。\(daily)\(net)"
    }

    @ViewBuilder private func valuation(_ cost: LedgerItemCost) -> some View {
        Divider()
        LedgerSectionHeading(title: "折旧与估值")
        LedgerFieldRow(title: "折旧方式", value: cost.method.title)
        if let days = cost.usefulLifeDays {
            LedgerFieldRow(title: "预计使用", value: "\(days) 天")
            money("预计残值", cost.residualCents)
            if let price = item.purchasePriceCents, let refund = cost.refundCents,
               cost.residualCents > price - refund {
                Text("退款后购入净额低于原定残值，估值以购入净额为限。").font(.footnote)
            }
        }
        money("累计折旧", cost.depreciatedCents, missing: "待核对")
        money(item.isOpen ? "当前估值" : "结束时估值", cost.estimatedValueCents, missing: "待核对")
        Text("以扣除退款后的购入金额估算。维修费和售出回收只影响成本。售出或退役后停止计天。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    @ViewBuilder private var actions: some View {
        Button { edit(.cost) } label: {
            Label("编辑持有成本", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        if item.isOpen {
            Menu {
                let toggle: LedgerItemAction = item.status == .idle ? .active : .idle
                Button(toggle.rawValue) { edit(toggle) }
                Button("登记售出") { edit(.sell) }
                Button("登记退役") { edit(.retire) }
            } label: {
                Label("变更物品状态", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }
}

@MainActor struct LedgerItemEditor: View {
    let api: APIClient
    let metadata: LedgerMetadata
    @StateObject private var store: LedgerItemEditorStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangAccountScope) private var scope
    @ObservedObject private var privacy = HomePrivacyStore.shared
    private var draft: LedgerItemDraft { store.draft }

    init(api: APIClient, userID: String, draft: LedgerItemDraft, metadata: LedgerMetadata) {
        self.api = api
        self.metadata = metadata
        _store = StateObject(wrappedValue: LedgerItemEditorStore(api: api, userID: userID, draft: draft))
    }

    var body: some View {
        NavigationStack {
            Form {
                if privacy.isBalanceHidden {
                    Text("金额已隐藏，请关闭后重新打开。")
                } else {
                    Group {
                        if let item = draft.item { Text(item.name).font(.headline) }
                        switch draft.action {
                        case .create, .cost:
                            if draft.action == .create { newItem }
                            costs
                            depreciation
                        case .sell, .retire:
                            closing
                        case .idle, .active:
                            Text("闲置期间仍计算持有天数、日均成本与折旧。")
                        }
                    }
                    .disabled(store.busy || store.frozen)
                    Section {
                        Text("仅保存物品与估值，不会新增或修改账单。实际收支请单独记账。")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let error = store.error { Text(error).foregroundStyle(.primary) }
                        if store.pending != nil {
                            Button("只查询新增回执") { submit(checking: true) }
                                .disabled(store.busy)
                        } else if !store.frozen {
                            Button("确认" + draft.action.rawValue) { submit() }.disabled(store.busy)
                        }
                        if store.busy { ProgressView() }
                    }.jizhangThemedRow()
                }
            }
            .jizhangThemedList()
            .jizhangDecimalKeyboardToolbar()
            .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
            .navigationTitle(draft.action.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.frozen ? "关闭" : "取消") { dismiss() }.disabled(store.busy)
                }
            }
        }
        .interactiveDismissDisabled(store.busy)
        .privacySensitive()
    }

    private var newItem: some View {
        Section {
            TextField("物品名称", text: $store.draft.name)
            TextField("分类（可选）", text: $store.draft.category)
            if let original = draft.original {
                LedgerFieldRow(title: "购入账单", value: LedgerFormat.date(original.date))
                Button("取消关联，改为手填") { store.draft.original = nil }
            } else {
                DatePicker("购入日期", selection: $store.draft.date, in: ...Date(), displayedComponents: .date)
                NavigationLink("选择已有购入支出") {
                    LedgerItemPurchasePicker(api: api, metadata: metadata) { original in
                        store.draft.original = original
                    }
                }
            }
        } header: {
            Text("物品档案")
        } footer: {
            Text("一件物品对应整笔支出时可关联原单。关联后以原单的日期和金额为准，退款按已确认份额自动核对。")
        }.jizhangThemedRow()
    }

    private var costs: some View {
        Section {
            if draft.linked {
                let price = draft.original?.amountCents ?? draft.item?.purchasePriceCents
                LedgerFieldRow(title: "购入金额", value: price.map(LedgerFormat.wrappingMoney) ?? "未记录")
                let refund = draft.original?.refundCents ?? draft.item?.cost?.refundCents
                LedgerFieldRow(title: "账单退款", value: refund.map(LedgerFormat.wrappingMoney) ?? "待核对")
            } else {
                amount("购入金额", text: $store.draft.price, optional: true)
                amount("累计退款", text: $store.draft.refund)
            }
            amount("累计维修费", text: $store.draft.repair)
            if draft.item?.status == .sold, draft.item?.saleTransactionId == nil {
                amount("售出回收", text: $store.draft.sale, optional: true)
            }
        } header: {
            Text("成本（元）")
        } footer: {
            Text("退款和维修费填写截至目前的合计。标有“未知可留空”的项目，填 0 表示金额确实为零。")
        }.jizhangThemedRow()
    }

    private var depreciation: some View {
        Section {
            Picker("折旧方式", selection: $store.draft.method) {
                Text("不折旧").tag(LedgerItemCost.Method.none)
                Text("直线折旧").tag(LedgerItemCost.Method.straightLine)
            }
            if draft.method == .straightLine {
                LabeledContent("使用天数") {
                    TextField("1 至 36500", text: $store.draft.life).keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                amount("预计残值（元）", text: $store.draft.residual)
            }
        } header: {
            Text("估值")
        } footer: {
            Text(draft.method == .straightLine
                 ? "按持有天数均匀折旧，达到预计使用天数后保留残值。修改设置会从购入日重新估算。"
                 : "不折旧时以扣除退款后的购入金额估值，保存后清除使用天数和残值。")
        }.jizhangThemedRow()
    }

    private var closing: some View {
        Section {
            DatePicker("结束日期", selection: $store.draft.date, in: ...Date(), displayedComponents: .date)
            if draft.action == .sell { amount("售出回收（元）", text: $store.draft.sale) }
        } footer: {
            Text("持有天数与折旧截至结束日。登记后移出当前每日成本汇总。")
        }.jizhangThemedRow()
    }

    private func amount(_ title: String, text: Binding<String>, optional: Bool = false) -> some View {
        LabeledContent(title) {
            TextField(optional ? "未知可留空" : "0.00", text: text)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }

    private func submit(checking: Bool = false) {
        guard !privacy.isBalanceHidden else { return }
        Task { if await store.save(scope: scope, checking: checking) { dismiss() } }
    }
}

@MainActor private struct LedgerItemPurchasePicker: View {
    let api: APIClient
    let metadata: LedgerMetadata
    let choose: (LedgerItemDraft.Purchase) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store = LedgerRefundSourceStore()
    @State private var search = ""

    var body: some View {
        List {
            if privacy.isBalanceHidden {
                Text("金额已隐藏，请返回。")
            } else {
                if store.loading { ProgressView() }
                if let error = store.error {
                    LedgerErrorView(message: error, showingPrevious: false) { Task { await reload() } }
                } else if !store.loading {
                    if store.hasLoaded && store.items.isEmpty { Text("没有匹配的购入支出。") }
                    ForEach(store.items) { row in
                        Button {
                            let summary = row.refundSummary
                            let refund = summary == nil ? 0 :
                                (summary?.remainingRefundableCents == nil ? nil : summary?.attributedRefundCents)
                            choose(.init(id: row.id, date: row.date, amountCents: row.amountCents,
                                         updatedAt: row.updatedAt, refundCents: refund))
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(LedgerFormat.wrappingMoney(row.amountCents)).font(.headline)
                                Text(LedgerFormat.date(row.date, time: true) + " · " + metadata.accountName(row.accountId))
                                Text(row.note.isEmpty ? metadata.categoryName(row.categoryId) : row.note)
                                if let summary = row.refundSummary { Text(summary.originalText(wrapping: true)) }
                            }.font(.subheadline)
                        }.disabled(row.type != .expense || row.isRefund || store.loadingMore)
                    }
                    if store.hasMore {
                        Button("加载更多支出") { Task { await store.next(api: api) } }.disabled(store.loadingMore)
                    }
                }
            }
        }
        .jizhangThemedList()
        .navigationTitle("选择购入支出")
        .searchable(text: $search, prompt: "搜索已有支出")
        .task(id: search) { await reload() }
    }

    private func reload() async {
        guard !privacy.isBalanceHidden else { return }
        await store.reload(api: api, text: search)
    }
}
