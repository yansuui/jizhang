import SwiftUI

@MainActor struct LedgerMonthlyReportView: View {
    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.jizhangAccountScope) private var scope
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store: LedgerMonthlyReportStore
    @State private var month: String
    @State private var confirmation: String?
    private let account: String?
    private let accountName: String?

    init(api: APIClient, month: String, account: String?, accountName: String?) {
        self.api = api
        self.account = account
        self.accountName = accountName
        _month = State(initialValue: month)
        _store = StateObject(wrappedValue: LedgerMonthlyReportStore(api: api))
    }

    private struct ReadKey: Equatable {
        let scope: String
        let revision: Int
        let month: String
        let account: String?
        let hidden: Bool
    }

    private var hidden: Bool { privacy.isBalanceHidden || scenePhase == .background }

    var body: some View {
        let key = ReadKey(scope: scope, revision: api.ledgerRevision, month: month, account: account, hidden: hidden)
        List {
            if hidden {
                Section {
                    Label("月报金额、分类和选读内容已隐藏", systemImage: "eye.slash")
                    Text("点右上角可恢复显示，与首页共用隐私设置。").font(.footnote)
                }.jizhangThemedRow()
            } else {
                monthPicker
                if let report = store.visible(month: month, account: account, scope: scope) {
                    overview(report)
                    if report.canReview { review(report) }
                    budgetSection(report)
                    if report.activeDays > 0 { comparison(report) }
                } else if let error = store.error {
                    LedgerErrorView(message: error, showingPrevious: false) { Task { await refresh() } }
                        .jizhangThemedRow()
                } else {
                    LedgerLoadingView(title: "正在读取月报…").jizhangThemedRow()
                }
            }
        }
        .jizhangThemedList()
        .navigationTitle("月度收支报告")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { privacy.toggleBalanceHidden() } label: {
                    Image(systemName: privacy.isBalanceHidden ? "eye.slash" : "eye")
                }.accessibilityLabel(privacy.isBalanceHidden ? "显示金额" : "隐藏金额")
            }
        }
        .task(id: key) { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog("让 AI 选读这份月报？", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { revision in
            Button("发送匿名汇总") {
                Task {
                    guard !hidden else { return }
                    await store.review(month: month, account: account, scope: scope, confirmedRevision: revision)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("仅向已配置的 AI 发送收支、预算、单日最高支出和分类变化等汇总。分类用代号表示，不发送账户、备注、日期或逐笔记录。每次确认都会重新请求，不会改账。")
        }
    }

    private func refresh() async {
        guard !Task.isCancelled else { return }
        confirmation = nil
        if hidden { store.reset(); return }
        await store.load(month: month, account: account, scope: scope)
    }

    private var monthPicker: some View {
        Section {
            HStack {
                Button { month = MonthlyBudgetSnapshot.shifted(month, by: -1) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.disabled(month <= "2000-01").accessibilityLabel("上月")
                Spacer()
                Text(LedgerFormat.monthDisplay(month)).font(.headline).monospacedDigit()
                Spacer()
                Button { month = MonthlyBudgetSnapshot.shifted(month, by: 1) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.disabled(month >= "9999-12").accessibilityLabel("下月")
            }.buttonStyle(.borderless)
        } footer: {
            Text((account == nil ? "全部账户" : accountName ?? "所选账户") + " · 北京时间 · 下拉刷新")
        }.jizhangThemedRow()
    }

    private func metric(_ name: String, _ amount: Int64) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(name).fixedSize()
                Spacer()
                Text(LedgerFormat.money(amount)).fixedSize()
            }
            VStack(alignment: .leading) { Text(name); Text(LedgerFormat.wrappingMoney(amount)) }
        }.monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }

    private func overview(_ report: LedgerMonthlyReport) -> some View {
        let summary = report.summary
        return Section {
            if report.phase != .closed {
                Text(report.phase == .future ? "该月尚未开始，仅列出已记记录。" : "本月尚未结束，合计包含已记的未来日期收支。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if report.activeDays == 0 {
                Label("该月暂无收支记录", systemImage: "calendar")
                Text("可切换月份，或补记后下拉刷新。转账不计入收支。").font(.footnote)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("月结余 · 有收支的日期共 \(report.activeDays) 天").font(.subheadline).foregroundStyle(.secondary)
                    Text(LedgerFormat.wrappingMoney(summary.surplusCents))
                        .font(.system(.title, design: .rounded).bold()).monospacedDigit()
                }
                metric("总收入", summary.incomeCents)
                metric("原始支出", summary.expenseCents)
                if let parts = summary.breakdown {
                    DisclosureGroup("收入构成与净消费") {
                        metric("普通收入", parts.ordinaryIncomeCents)
                        metric("工资", parts.salaryIncomeCents)
                        metric("到账退款", parts.refundIncomeCents)
                        metric("不含退款收入", parts.incomeExcludingRefundsCents)
                        metric("净消费", parts.netConsumptionCents)
                    }
                }
                if let peak = report.peakDay { metric(peak.day + " 支出最高", peak.expenseCents) }
            }
        } footer: {
            Text("收入含到账退款，结余为总收入减原始支出。净消费为原始支出减到账退款。")
        }.jizhangThemedRow().privacySensitive()
    }

    private func review(_ report: LedgerMonthlyReport) -> some View {
        Section {
            ForEach(Array(store.highlights.enumerated()), id: \.offset) { _, text in
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
            if let error = store.reviewError { Text(error).font(.footnote).foregroundStyle(.secondary) }
            if store.reviewing {
                ProgressView("正在选读…")
            } else {
                Button { confirmation = report.revision } label: {
                    Label(store.highlights.isEmpty ? "让 AI 挑选月报重点" : "重新选读", systemImage: "sparkles")
                }
            }
        } footer: {
            Text("AI 只挑选重点。数字和说明来自这份月报，基础报告可独立查看。")
        }.jizhangThemedRow().privacySensitive()
    }

    private func budgetSection(_ report: LedgerMonthlyReport) -> some View {
        Section("月度预算 · 按原始支出核对") {
            if let budget = report.budget {
                metric("预算", budget.limitCents)
                metric("已用", budget.usedCents)
                Text(LedgerMonthlyReport.Budget.deviation(budget.remainingCents)).font(.headline)
                if !budget.categories.isEmpty {
                    DisclosureGroup("分类限额") {
                        ForEach(budget.categories) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).font(.headline)
                                Text("已用 " + LedgerFormat.wrappingMoney(item.usedCents) + " / " + LedgerFormat.wrappingMoney(item.limitCents))
                                Text(LedgerMonthlyReport.Budget.deviation(item.remainingCents))
                            }.font(.subheadline).monospacedDigit()
                        }
                    }
                }
            } else {
                Text(account == nil ? "该月尚未设置预算。可在「计划 → 月度预算」中设置。" : "预算覆盖全部账户。请在统计页选择全部账户后核对。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }.jizhangThemedRow().privacySensitive()
    }

    private func comparison(_ report: LedgerMonthlyReport) -> some View {
        Section("与上月对比") {
            if report.phase != .closed {
                Text("月份结束后再对比完整自然月。").font(.subheadline)
            } else if !report.comparable {
                Text("上月没有收支记录，暂不判断变化。").font(.subheadline)
            } else {
                let descriptions = report.highlights
                ForEach(["income", "expense", "surplus"], id: \.self) { key in
                    if let text = descriptions[key] { Text(text).monospacedDigit() }
                }
                if !report.categoryChanges.isEmpty {
                    Text("支出变化最大的分类 · 最多三项").font(.footnote).foregroundStyle(.secondary)
                    ForEach(report.categoryChanges) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.headline)
                            Text("上月 " + LedgerFormat.wrappingMoney(item.previousCents) + " · 本月 " + LedgerFormat.wrappingMoney(item.amountCents))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.monospacedDigit()
                    }
                }
            }
        }.jizhangThemedRow().privacySensitive()
    }
}
