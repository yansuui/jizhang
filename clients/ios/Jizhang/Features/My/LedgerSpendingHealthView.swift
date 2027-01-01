import Charts
import SwiftUI

@MainActor struct LedgerSpendingHealthView: View {
    private typealias Point = LedgerSpendingHealth.Point

    private struct ReadKey: Equatable {
        let month: String
        let revision: Int
        let visible: Bool
    }

    private enum Metric: String, CaseIterable {
        case surplus = "结余率"
        case usage = "预算使用率"
        case debt = "负债变化"

        func value(_ point: Point) -> Int64? {
            switch self {
            case .surplus: return point.surplusBps
            case .usage: return point.budget?.usageBps
            case .debt: return point.liabilities?.changeCents
            }
        }

        func label(_ point: Point) -> String {
            switch self {
            case .surplus: return point.surplusLabel
            case .usage: return point.budgetLabel
            case .debt: return point.liabilities.map { LedgerMonthlyReport.difference($0.changeCents) } ?? "无计入范围"
            }
        }
    }

    @ObservedObject private var api: APIClient
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: LedgerSpendingHealthStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var scheme
    @State private var month: String
    @State private var metric = Metric.surplus
    @State private var selection: String?

    init(api: APIClient, month: String, scope: String, defaults: UserDefaults = .standard) {
        self.api = api
        _month = State(initialValue: month)
        _store = StateObject(wrappedValue: LedgerSpendingHealthStore(api: api, scope: scope, defaults: defaults))
    }

    private var hidden: Bool { privacy.isBalanceHidden || scenePhase != .active }

    var body: some View {
        let key = ReadKey(month: month, revision: api.ledgerRevision, visible: store.enabled && !hidden)
        List {
            Section {
                Toggle("开启消费健康度", isOn: Binding(
                    get: { @MainActor in store.enabled }, set: { @MainActor value in store.setEnabled(value) }
                )).accessibilityIdentifier("spendingHealth.enabled")
            } footer: {
                Text("仅在本机为当前账号保存开关。打开此页时按全部账户核对收支和预算，负债沿用资产总览范围。关闭后停止读取并清除本页数据。")
            }.jizhangThemedRow()
            if store.enabled {
                if hidden {
                    Label("金额、比例和趋势已隐藏", systemImage: "eye.slash").jizhangThemedRow()
                } else {
                    monthPicker
                    if let report = store.visible(month: month) {
                        let selected = report.points.first { $0.month == selection } ?? report.points.last
                        if let selected {
                            trend(report.points, selected)
                            details(selected)
                        }
                    } else if let error = store.error {
                        LedgerErrorView(message: error, showingPrevious: false) { Task { await refresh() } }
                            .jizhangThemedRow()
                    } else {
                        LedgerLoadingView(title: "正在核对收支、预算和负债…").jizhangThemedRow()
                    }
                }
            }
        }
        .jizhangThemedList()
        .navigationTitle("消费健康度")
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
    }

    private func refresh() async {
        guard !Task.isCancelled else { return }
        if !store.enabled || hidden { selection = nil }
        await store.load(month: month, hidden: hidden)
    }

    private var monthPicker: some View {
        let current = store.visible(month: month).map { LedgerNetAssetHistoryFilter.month(at: $0.calculatedAt) }
            ?? MonthlyBudgetSnapshot.month()
        return Section {
            HStack {
                Button { shift(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.disabled(month <= "2000-01").accessibilityLabel("截止月份前移")
                Spacer()
                Text("截至 " + LedgerFormat.monthDisplay(month)).font(.headline)
                Spacer()
                Button { shift(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.disabled(month >= current).accessibilityLabel("截止月份后移")
            }.buttonStyle(.borderless)
            if month != current {
                Button("回到本月") { selection = nil; month = current }
            }
        } footer: {
            Text("按北京时间查看截至所选月份的六个自然月。只列出可核对的指标，不打分。")
        }.jizhangThemedRow()
    }

    private func shift(_ offset: Int) {
        guard let next = LedgerNetAssetHistoryFilter.shifted(month, by: offset) else { return }
        selection = nil
        month = next
    }

    private func trend(_ points: [Point], _ selected: Point) -> some View {
        Section {
            Picker("趋势指标", selection: $metric) {
                ForEach(Metric.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }.pickerStyle(.menu)
            if points.contains(where: { metric.value($0) != nil }) {
                chart(points, selected)
            }
            ForEach(points.reversed()) { point in
                Button { selection = point.month } label: {
                    HStack {
                        Image(systemName: selected.id == point.id ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                        row(point.month + (point.closed ? "" : " · 未结束"), metric.label(point))
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected.id == point.id ? .isSelected : [])
            }
        } header: {
            Text(metric == .debt ? "每月负债增减（元）" : "每月比例（%）")
        } footer: {
            Text("点月份核对下方明细。没有比例的月份留空。环比仅比较相邻、已结束、各有至少两天收支记录且都有相应比例的月份。")
        }.jizhangThemedRow().privacySensitive()
    }

    private func chart(_ points: [Point], _ selected: Point) -> some View {
        let palette = preset.palette(for: scheme)
        let tint = palette.readableTint(palette.accent, on: palette.cardSurface, minimumContrast: 4.5)
        return Chart(points) { point in
            if let value = metric.value(point) {
                BarMark(x: .value("月份", point.month), y: .value(metric.rawValue, Double(value) / 100))
                    .foregroundStyle(tint.opacity(selected.month == point.month ? 1 : 0.7))
                    .accessibilityLabel(Text(LedgerFormat.monthDisplay(point.month)))
                    .accessibilityValue(Text(metric.label(point)))
            }
        }
        .chartXScale(domain: points.map(\.month))
        .chartXAxis {
            AxisMarks(values: points.map(\.month)) { axis in
                if let key = axis.as(String.self) {
                    AxisValueLabel { Text(LedgerFormat.shortMonthDisplay(key)) }
                }
            }
        }
        .frame(height: 148)
        .accessibilityLabel(metric.rawValue + (metric == .debt ? "，单位元" : "，单位百分比"))
    }

    private func row(_ name: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(name).fixedSize()
                Spacer()
                Text(value).bold().fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) { Text(name); Text(value).bold() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }.monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func change(_ delta: Int64?) -> some View {
        if let delta {
            let size = NSDecimalNumber(decimal: Decimal(abs(delta)) / 100).stringValue
            Text(delta == 0 ? "与上月持平" : "比上月" + (delta > 0 ? "上升 " : "下降 ") + size + " 个百分点")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func details(_ point: Point) -> some View {
        Section {
            if !point.closed {
                Text("本月未结束。收支和预算含已记的未来日期记录，负债只算到读取时刻。").font(.footnote)
            }
            if point.activeDays == 0 { Text("该月暂无收支。转账和借款本金不计入收支。") }
            row("结余率", point.surplusLabel)
            change(point.surplusChangeBps)
            row("总收入", LedgerFormat.wrappingMoney(point.incomeCents))
            row("其中到账退款", LedgerFormat.wrappingMoney(point.refundIncomeCents))
            row("原始支出", LedgerFormat.wrappingMoney(point.expenseCents))
            row("结余", LedgerFormat.wrappingMoney(point.surplusCents))
            NavigationLink("核对当月收支记录") {
                LedgerEntriesView(api: api, query: LedgerEntriesQuery(bills: point.bills, filter: .cashflow)).id(api.identity)
            }
        } header: {
            Text(LedgerFormat.monthDisplay(point.month) + " · 有收支的日期共 \(point.activeDays) 天")
        } footer: {
            Text("结余率 =（总收入 − 原始支出）÷ 总收入。月底后，至少两天有收支且有退款以外的收入时显示。")
        }.jizhangThemedRow().privacySensitive()
        Section {
            row("预算使用率", point.budgetLabel)
            change(point.budgetChangeBps)
            if let budget = point.budget {
                row("月度预算", LedgerFormat.wrappingMoney(budget.limitCents))
                row("已用", LedgerFormat.wrappingMoney(point.expenseCents))
                row("预算差额", budget.limitCents == 0 && point.expenseCents == 0
                    ? "没有支出" : LedgerMonthlyReport.Budget.deviation(budget.remainingCents))
            }
            NavigationLink("核对月报和预算偏差") {
                LedgerMonthlyReportView(api: api, month: point.month, account: nil, accountName: nil).id(api.identity)
            }
        } footer: {
            Text("使用率 = 原始支出 ÷ 月度预算。退款不回补限额。零元预算仍可核对超支。")
        }.jizhangThemedRow().privacySensitive()
        Section {
            if let debt = point.liabilities {
                row("负债变化", Metric.debt.label(point))
                row("月初前", LedgerFormat.wrappingMoney(debt.openingCents))
                row(point.closed ? "月末" : "截至 " + LedgerFormat.date(debt.at, time: true),
                    LedgerFormat.wrappingMoney(debt.closingCents))
                NavigationLink("核对净资产历史与账户贡献") {
                    LedgerNetAssetHistoryView(api: api, initialFilter: point.history)
                }
            } else { Text("当前没有计入资产总览的账户或借款余额。") }
        } header: {
            Text("负债变化 · 按当前资产范围回溯")
        } footer: {
            Text("负债变化 = 期末负债 − 期初负债。负债含计入总览的账户负余额绝对值及待还本金，转账与对账也会影响。期初日期与账户设置历史不完整，期初余额沿用到各月，补记或更正会重算。")
        }.jizhangThemedRow().privacySensitive()
    }
}
