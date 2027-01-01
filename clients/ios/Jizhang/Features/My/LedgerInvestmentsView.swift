import SwiftUI

@MainActor struct LedgerInvestmentsView: View {
    @ObservedObject var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if privacy.isBalanceHidden || phase != .active || !api.hasSession {
                ContentUnavailableView("金额已隐藏", systemImage: "eye.slash",
                                       description: Text("回到前台并在首页显示金额后，可核对投资记录。"))
            } else {
                InvestmentPanel(api: api).id(api.identity)
            }
        }
        .navigationTitle(LedgerInvestmentBook.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct InvestmentEditorTarget: Identifiable {
    let id = UUID()
    let book: LedgerInvestmentBook
    let position: InvestmentPosition?
}

@MainActor private struct InvestmentPanel: View {
    @ObservedObject private var api: APIClient
    @StateObject private var store: LedgerOnlineStore<LedgerInvestmentBook>
    @State private var target: InvestmentEditorTarget?
    @State private var changed = false

    init(api: APIClient) {
        self.api = api
        _store = StateObject(wrappedValue: LedgerOnlineStore<LedgerInvestmentBook>(api: api))
    }

    var body: some View {
        List {
            if store.busy { LedgerLoadingView(title: "正在核对持仓…") }
            if let notice = store.notice {
                Section {
                    Text(notice)
                    if let pending = store.pending { Text("待核对 · " + (pending.body["name"].stringValue ?? "")) }
                    Button(store.pending == nil ? "重新读取" : "核对回执") { Task { await store.load() } }
                    if store.canRetry {
                        Button("用原编号和原内容重试") { Task { await store.load(retry: true) } }
                    }
                }.disabled(store.busy).jizhangThemedRow()
            } else if let book = store.book {
                overview(book)
                if book.items.isEmpty {
                    LedgerEmptyView(title: "暂无持仓，买入后可登记分红和报价", symbol: "chart.line.uptrend.xyaxis")
                }
                ForEach(book.items) { item in
                    position(item, book: book)
                }
                Section {
                    NavigationLink { LedgerTransfersView(api: api).id(api.identity) } label: {
                        Label("资金转入或转出", systemImage: "arrow.left.arrow.right")
                    }
                    NavigationLink { LedgerNetAssetHistoryView(api: api) } label: {
                        Label("核对净资产历史", systemImage: "chart.xyaxis.line")
                    }
                } footer: {
                    Text("账户间调拨使用转账。手动投资进度不影响这里的持仓和现金。投资收益单列，日常收支不重复记入。")
                }.jizhangThemedRow()
            }
        }
        .jizhangThemedList()
        .privacySensitive()
        .task(id: api.ledgerRevision) { await store.load() }
        .refreshable { await store.load() }
        .sheet(item: $target) { editor in
            InvestmentEditor(target: editor) { write in
                guard store.writable, store.book?.revision == editor.book.revision else {
                    changed = true
                    return
                }
                Task { await store.confirm(write) }
            }
        }
        .alert("未提交，请重新核对最新记录", isPresented: $changed) {
            Button("刷新") { Task { await store.load() } }
        }
    }

    private func metric(_ title: String, _ cents: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(cents.map(LedgerFormat.wrappingMoney) ?? "未知 · 待补价")
                .font(.headline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 2)
    }

    private func overview(_ book: LedgerInvestmentBook) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("累计收益 · 全部结算账户").font(.subheadline).foregroundStyle(.secondary)
                Text(book.totalGainCents.map(LedgerFormat.wrappingMoney) ?? "未知 · 待补价")
                    .font(.title.bold()).monospacedDigit()
                if book.missingPriceCount > 0 {
                    Text("有 \(book.missingPriceCount) 项缺少报价，暂按剩余成本计入估值。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 6)
            metric("已实现收益（含分红）", book.realizedCents)
            metric("未实现收益", book.unrealizedCents)
            metric(book.missingPriceCount > 0 ? "持仓暂估" : "持仓市值", book.valueCents)
            metric("剩余成本", book.costCents)
            metric("累计现金分红", book.dividendCents)
            metric("累计交易费", book.feeCents)
            if book.accounts.contains(where: { !$0.disabled }) {
                Button { target = InvestmentEditorTarget(book: book, position: nil) } label: {
                    Label("登记买入", systemImage: "plus.circle.fill")
                }.disabled(!store.writable)
            } else {
                Text("请先在账户页添加或启用非信用卡账户。")
            }
        } footer: {
            Text("以人民币记录。买入费用计入成本，卖出费用从到账额中扣除。市值沿用最近一次手动报价。")
        }.jizhangThemedRow()
    }

    @ViewBuilder private func position(_ item: InvestmentPosition, book: LedgerInvestmentBook) -> some View {
        if let account = book.accounts.first(where: { $0.id == item.accountId }) {
            Section {
                Text(account.name + (account.includeInAssets ? " · 计入总览" : " · 未计入总览") +
                     (account.disabled ? " · 已停用" : "")).foregroundStyle(.secondary)
                Text(item.quantityMicros == 0 ? "已清仓" : LedgerInvestmentDraft.units(item.quantityMicros) + " 份")
                    .font(.headline).monospacedDigit()
                metric("剩余成本", item.costCents)
                if let price = item.priceCents, let time = item.priceAt {
                    metric("每份报价 · " + LedgerFormat.date(time, time: true), price)
                }
                metric(item.marketValueCents == nil ? "持仓暂估 · 缺报价" : "持仓市值", item.valueCents)
                metric("已实现收益（含分红）", item.realizedCents)
                metric("未实现收益", item.unrealizedCents)
                if !account.disabled {
                    Button("登记买卖、分红或报价") {
                        target = InvestmentEditorTarget(book: book, position: item)
                    }.disabled(!store.writable)
                }
                DisclosureGroup("查看记录（\(item.entries.count)）") {
                    ForEach(item.entries.reversed()) { entry in
                        entryRow(entry)
                    }
                }
            } header: {
                Text(item.name).textCase(nil)
            }.jizhangThemedRow()
        }
    }

    private func entryRow(_ row: InvestmentEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(row.kind.title + " · " + LedgerFormat.date(row.date, time: true)).font(.headline)
            if row.kind == .quote {
                metric("每份报价", row.priceCents)
            } else {
                if row.kind.trade {
                    Text(LedgerInvestmentDraft.units(row.quantityMicros) + " 份")
                    metric("成交额", row.amountCents)
                    metric("交易费", row.feeCents)
                }
                if row.kind == .sell { metric("卖出成本", row.soldCostCents) }
                if row.kind != .buy { metric("本次已实现", row.realizedCents) }
                metric("现金变动", row.cashCents)
            }
            Text("余 " + LedgerInvestmentDraft.units(row.remainingMicros) + " 份 · 成本 " +
                 LedgerFormat.wrappingMoney(row.remainingCostCents)).font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
}

@MainActor private struct InvestmentEditor: View {
    let target: InvestmentEditorTarget
    let confirm: (LedgerInvestmentWrite) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LedgerInvestmentDraft
    @State private var pending: LedgerInvestmentWrite?
    @State private var issue: String?

    init(target: InvestmentEditorTarget, confirm: @escaping (LedgerInvestmentWrite) -> Void) {
        self.target = target
        self.confirm = confirm
        let account = target.position?.accountId ?? target.book.accounts.first(where: { !$0.disabled })?.id ?? ""
        let needsPrice = target.position.map { $0.marketValueCents == nil } ?? false
        _draft = State(initialValue: LedgerInvestmentDraft(kind: needsPrice ? .quote : .buy,
            accountID: account, name: target.position?.name ?? ""))
    }

    private var account: LedgerInvestmentBook.Account? { target.book.accounts.first { $0.id == draft.accountID } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let position = target.position {
                        Text(position.name).font(.headline)
                        Text(account?.name ?? "")
                        Picker("记录类型", selection: $draft.kind) {
                            ForEach(InvestmentKind.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.onChange(of: draft.kind) { _, _ in
                            draft.quantity = ""
                            draft.amount = ""
                            draft.fee = ""
                            issue = nil
                        }
                    } else {
                        Picker("结算账户", selection: $draft.accountID) {
                            ForEach(target.book.accounts.filter { !$0.disabled }) { Text($0.name).tag($0.id) }
                        }
                        TextField("标的名称或代码", text: $draft.name)
                    }
                    if account?.includeInAssets == false {
                        Text("该账户的现金和持仓均不计入资产总览。").font(.footnote)
                    }
                    DatePicker("记录时间", selection: $draft.date, in: ...Date(), displayedComponents: [.date,.hourAndMinute])
                        .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
                } footer: {
                    Text("按北京时间补录。同一账户的同名标的合并核算，补录会重算后续收益。")
                }
                Section {
                    if draft.kind.trade {
                        TextField("份额（最多六位小数）", text: $draft.quantity).keyboardType(.decimalPad)
                        TextField("成交总额（元，不含交易费）", text: $draft.amount).keyboardType(.decimalPad)
                        TextField("交易费（元，默认 0）", text: $draft.fee).keyboardType(.decimalPad)
                    } else {
                        TextField(draft.kind == .quote ? "每份报价（元）" : "分红到账额（元）", text: $draft.amount)
                            .keyboardType(.decimalPad)
                    }
                } footer: {
                    Text(draft.kind == .quote ? "只更新估值。零报价会将市值记为零。" :
                         "确认后将变更结算账户的现金。请勿再用普通收支重复登记。")
                }
                if let issue { Text(issue).foregroundStyle(.secondary) }
                Button("核对并确认") {
                    do { pending = try draft.write(book: target.book) }
                    catch { issue = error.localizedDescription }
                }
            }
            .privacySensitive()
            .navigationTitle(draft.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .alert(item: $pending) { write in
                Alert(title: Text("确认" + draft.kind.title + "？"), message: Text(summary(write)),
                      primaryButton: .default(Text("确认保存")) { dismiss(); confirm(write) },
                      secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private func summary(_ write: LedgerInvestmentWrite) -> String {
        let body = write.body
        var lines = [account?.name ?? "", body["name"].stringValue ?? "",
                     LedgerFormat.date(body["date"].intValue ?? 0, time: true)]
        let amount = body["amountCents"].intValue ?? 0
        let fee = body["feeCents"].intValue ?? 0
        if draft.kind.trade {
            lines.append(LedgerInvestmentDraft.units(body["quantityMicros"].intValue ?? 0) + " 份")
            lines.append("成交额 " + LedgerFormat.money(amount) + " · 交易费 " + LedgerFormat.money(fee))
        }
        if draft.kind == .quote {
            lines.append("每份 " + LedgerFormat.money(body["priceCents"].intValue ?? 0) + "，现金不变")
        } else {
            lines.append(draft.kind == .buy ? "扣款 " + LedgerFormat.money(amount + fee) :
                         "到账 " + LedgerFormat.money(amount - fee))
        }
        lines.append("保存后无法单笔撤销。")
        return lines.joined(separator: "\n")
    }
}
