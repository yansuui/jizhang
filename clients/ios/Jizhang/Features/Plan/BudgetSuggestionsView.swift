import SwiftUI

@MainActor struct BudgetSuggestionsView: View {
    @ObservedObject var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if privacy.isBalanceHidden || phase != .active || !api.hasSession {
                ContentUnavailableView("金额已隐藏", systemImage: "eye.slash",
                                       description: Text("回到前台并在首页显示金额后，可核对本月预算建议。"))
            } else {
                BudgetSuggestionPanel(api: api).id(api.ledgerRevision)
            }
        }
        .navigationTitle(BudgetSuggestionBook.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor private struct BudgetSuggestionPanel: View {
    typealias Page = BudgetSuggestionBook
    @ObservedObject private var api: APIClient
    @StateObject private var store: LedgerOnlineStore<Page>
    @StateObject private var ai = BudgetRecommendationStore()
    @State private var prompt: Prompt?

    private enum Prompt: Identifiable {
        case recommend(String)
        case save(BudgetSuggestionWrite, String)
        var id: String {
            switch self {
            case .recommend(let revision): return revision
            case .save(let write, _): return write.operationID
            }
        }
    }

    init(api: APIClient) {
        self.api = api
        _store = StateObject(wrappedValue: LedgerOnlineStore<Page>(api: api))
    }

    private func money(_ cents: Int64) -> String { LedgerFormat.wrappingMoney(cents) }
    private var ready: Bool { store.writable && !ai.busy && !ai.stale }

    var body: some View {
        List {
            if store.busy { LedgerLoadingView(title: "正在核对预算…") }
            if let notice = store.notice {
                Section {
                    Text(notice)
                    if let write = store.pending {
                        Text("待核对 · " + write.month + " · " + money(write.totalCents))
                    }
                    Button(store.pending == nil ? "重新读取" : "核对回执") { Task { await reload() } }
                    if store.canRetry {
                        Button("用原编号和原金额重试") { Task { await store.load(retry: true) } }
                    }
                }.disabled(store.busy).jizhangThemedRow()
            } else if let page = store.book {
                overview(page)
                if !page.options.isEmpty {
                    recommendation(page)
                    ForEach(page.options, id: \.choice) { option in
                        proposal(option, page)
                    }
                }
                evidence(page)
            }
        }
        .jizhangThemedList()
        .privacySensitive()
        .task { await reload() }
        .refreshable { await reload() }
        .onDisappear { ai.clear(); prompt = nil }
        .alert(item: $prompt) { item in
            switch item {
            case .recommend(let revision):
                return Alert(title: Text("请 AI 推荐方案？"),
                    message: Text("将前三个月支出、本月预算和已用、分类合计、固定开销合计、目标预留后的参考额和候选方案发送给已配置的 AI。仅获取推荐，不保存预算。"),
                    primaryButton: .default(Text("发送汇总")) {
                        guard ready, let page = store.book else { return }
                        Task { await ai.request(page, api: api, confirmedRevision: revision) }
                    }, secondaryButton: .cancel(Text("取消")))
            case .save(let write, let summary):
                return Alert(title: Text("确认更新 " + write.month + " 的预算？"),
                    message: Text(summary + "。分类限额和发薪日不变，不会生成账单或存钱记录。"),
                    primaryButton: .default(Text("确认保存")) {
                        guard ready, store.book?.revision == write.revision else { return }
                        Task { await store.confirm(write) }
                    }, secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private func reload() async {
        prompt = nil
        ai.clear()
        await store.load()
    }

    private func original(_ page: Page) -> String {
        page.budgetRevision == 0 ? "未设置" : money(page.totalCents)
    }

    private func overview(_ page: Page) -> some View {
        Section(page.month + " · 全部账户") {
            metric("当前月预算", original(page))
            metric("本月已用", money(page.usedCents))
            metric("建议下限", money(page.floorCents))
            Text("已用、分类限额合计和固定开销可能重叠，下限取三者中最高的一项。请先核对尚未关联的扣款。")
                .font(.footnote).foregroundStyle(.secondary)
            if page.options.isEmpty {
                Text("前三个完整自然月中有月份没有支出记录。暂不推算，可返回手动设置预算。")
            }
        }.jizhangThemedRow()
    }

    private func recommendation(_ page: Page) -> some View {
        Section("AI 推荐 · 可选") {
            if let pick = ai.result, let reason = pick.reason(in: page) {
                Label("推荐" + pick.choice.title, systemImage: "sparkles").font(.headline)
                Text(reason)
            }
            if let message = ai.message { Text(message) }
            if ai.stale {
                Button("重新读取") { Task { await reload() } }
            } else if ai.busy {
                ProgressView("正在核对方案…")
            } else {
                Button("请 AI 推荐方案") { prompt = .recommend(page.revision) }.disabled(!ready)
            }
        }.jizhangThemedRow()
    }

    private func proposal(_ option: Page.Option, _ page: Page) -> some View {
        Section(option.choice.title) {
            metric("调整前", original(page))
            metric("调整后", money(option.totalCents))
            Text(explanation(option, page)).font(.subheadline).foregroundStyle(.secondary)
            if page.budgetRevision > 0 && page.totalCents == option.totalCents {
                Text("与当前预算相同，无需保存。")
            } else {
                Button("采用此方案") {
                    guard let write = page.write(for: option) else { return }
                    let summary = "调整前 " + original(page) + "，调整后 " + money(option.totalCents)
                    prompt = .save(write, summary)
                }.disabled(!ready)
            }
        }.jizhangThemedRow()
    }

    private func explanation(_ option: Page.Option, _ page: Page) -> String {
        let basis = option.choice == .mean ? "前三个月平均每月支出 " : "将前三个月的支出从低到高排列，中间值为 "
        var text = basis + money(option.referenceCents) + "。"
        if let cap = page.goalCapCents, cap < page.floorCents {
            text += "预留后不足以覆盖建议下限，按下限计算。请核对固定开销和目标。"
        } else if option.totalCents > option.referenceCents {
            text += "调高至建议下限。"
        } else if option.totalCents < option.referenceCents {
            text += "为存钱目标留出空间，降至预留后的参考额。"
        }
        return text
    }

    @ViewBuilder private func evidence(_ page: Page) -> some View {
        Section("前三个月 · 全部账户") {
            ForEach(page.history, id: \.month) { item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.month).font(.headline)
                    metric("原始支出", money(item.expenseCents))
                    metric("不含退款的收入", money(item.incomeExcludingRefundsCents))
                }
            }
            Text("按北京自然月统计。退款不抵减原始支出，转账不计入收支。")
                .font(.footnote).foregroundStyle(.secondary)
        }.jizhangThemedRow()
        Section("本月固定开销") {
            metric("已核对实支", money(page.fixed.actualCents))
            metric("待确认", money(page.fixed.pendingCents))
            metric("尚未生成", money(page.fixed.ungeneratedCents))
            metric("合计", money(page.fixedCents))
            Text("实支按入账月统计，待确认与未生成按计划月统计。已核对的计划金额不再相加。")
            if page.fixed.reviewCount > 0 {
                Text("另有 \(page.fixed.reviewCount) 期原单已失效，未计入。请在固定支出中核对。")
            }
        }.jizhangThemedRow()
        Section("存钱目标 · 手动确认") {
            if let goal = page.goal {
                metric("目标日", goal.dueDay)
                metric("还差", money(goal.gapCents))
                if goal.gapCents == 0 { Text("已达标，本月不再预留。") }
                else if let reserve = goal.monthlyCents {
                    metric("含本月共 \(goal.months) 个月，每月预留", money(reserve))
                    if let income = page.averageIncomeCents, let cap = page.goalCapCents {
                        metric("月均收入（不含退款）", money(income))
                        metric("预留后参考额", money(cap))
                        if reserve > income { Text("月均收入不足以覆盖预留，请核对目标和日期。") }
                    } else { Text("前三个月中有月份未记录退款以外的收入，暂不根据目标调整预算。") }
                } else { Text("目标已过期，请先核对日期。本次未扣除预留。") }
            } else { Text("未设置目标，本次未扣除预留。") }
        }.jizhangThemedRow()
        Section("保留现有设置") {
            metric("分类限额合计", money(page.categoryTotalCents))
            ForEach(page.categories, id: \.categoryId) { item in metric(item.name, money(item.limitCents)) }
            metric("发薪日", page.payDay.map { "每月 \($0) 日" } ?? "未设置")
        }.jizhangThemedRow()
    }

    private func metric(_ name: String, _ amount: String) -> some View {
        LabeledContent(name) { Text(amount).monospacedDigit().multilineTextAlignment(.trailing) }
            .fixedSize(horizontal: false, vertical: true)
    }
}
