import SwiftUI

/// Uses the visible statistics snapshot, including the account and Beijing date bounds.
@MainActor struct AnnualReportOverview: View {
    let api: APIClient
    let report: LedgerStatisticsReport
    @Environment(\.dynamicTypeSize) private var typeSize

    private var summary: LedgerStatisticsReport.Summary { report.summary }
    private var closed: Bool { (report.window.calculatedAt ?? 0) >= report.window.to }

    var body: some View {
        HeroOverviewCard {
            LedgerSectionHeading(title: report.window.label + (closed ? "结余" : "已记结余"), subtitle: coverage)
            Text(LedgerFormat.wrappingMoney(summary.surplusCents))
                .font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true).privacySensitive()
            if let rate = report.displaySurplusRate {
                Text("结余率 " + rate.formatted(.percent.precision(.fractionLength(1))) + " · 结余 ÷ 总收入")
                    .font(.subheadline.weight(.semibold)).monospacedDigit().privacySensitive()
            } else if report.annual != nil {
                explanation(rateNote)
            }
            Divider()
            detail("总收入", .income, summary.incomeCents)
            detail("原始支出", .expense, summary.expenseCents)
            detail("到账退款（已计收入）", .refund, summary.refundIncomeCents)
            if let breakdown = summary.breakdown {
                amount("净消费", breakdown.netConsumptionCents)
                explanation("总收入含退款。净消费按原始支出减去本年到账退款计算。")
                DisclosureGroup("收入构成") {
                    detail("普通收入", .ordinary, breakdown.ordinaryIncomeCents)
                    detail("工资", .salary, breakdown.salaryIncomeCents)
                    amount("不含退款的收入", breakdown.incomeExcludingRefundsCents)
                }.font(.subheadline)
            }
            if let annual = report.annual {
                if annual.futureEntryCount > 0 {
                    explanation("全年收支含 \(annual.futureEntryCount) 笔未来日期记录，净资产只算到查询时刻。")
                }
            } else {
                explanation("当前服务器仅提供基础统计。升级后可查看年度结余率、同比和净资产变化。")
            }
            ledgerLink("查看本年全部收支")
        }
        if let annual = report.annual {
            LedgerCard {
                LedgerSectionHeading(title: "净资产变化", subtitle: report.accountId == nil ? "当前计入总览的账户及应收应付" : "所选账户余额变化")
                if let assets = annual.netAssets, let filter = report.annualHistoryFilter {
                    amount("年初", assets.opening.netCents)
                    amount(closed ? "年末" : "截至查询时", assets.closing.netCents)
                    Divider()
                    amount("净变化", assets.changeCents)
                    if !assets.complete {
                        Label("历史数据不完整", systemImage: "info.circle").font(.footnote.weight(.semibold))
                        explanation("未留存期初生效日和历次账户设置，按当前范围和现有账目回溯。转账和对账调整也可能影响净变化。")
                    } else {
                        explanation("当前没有计入资产的账户。")
                    }
                    NavigationLink {
                        LedgerNetAssetHistoryView(api: api, initialFilter: filter)
                    } label: {
                        Label("核对月末与账户明细", systemImage: "chart.xyaxis.line").frame(minHeight: 44)
                    }
                } else {
                    explanation("此范围无法回溯净资产。已删除账户的收支仍可查看。")
                }
            }
            if !annual.comparable {
                LedgerCard {
                    LedgerSectionHeading(title: "年度同比")
                    explanation(annual.previousRecordedMonths == 0
                        ? "上年没有收支记录，暂不比较。"
                        : "本年记录覆盖 \(annual.recordedMonths) 个月，上年覆盖 \(annual.previousRecordedMonths) 个月。两个自然年均结束且每月有记录时才显示同比。")
                    if annual.previousRecordedMonths > 0 { ledgerLink("核对上年收支", previous: true) }
                }
            }
        }
    }

    private var coverage: String {
        guard let annual = report.annual else { return "按北京时间统计" }
        if annual.recordedMonths == 0 { return "所选范围没有收支记录" }
        return "有收支记录的月份 \(annual.recordedMonths) / 12 · 北京时间"
    }

    private var rateNote: String {
        if !closed { return "年度尚未结束，暂不计算全年结余率。" }
        if summary.incomeCents == 0 { return "全年收入为零，无法计算结余率。" }
        return "部分月份没有收支记录，暂不计算全年结余率。"
    }

    private func explanation(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func amount(_ title: String, _ cents: Int64) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return layout {
            Text(title).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Text(LedgerFormat.wrappingMoney(cents)).font(.headline).monospacedDigit()
                .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true).privacySensitive()
        }
    }

    private func detail(_ title: String, _ kind: LedgerEntriesQuery.Filter, _ cents: Int64) -> some View {
        NavigationLink {
            LedgerEntriesView(api: api, query: report.annualLedgerQuery(kind)).id(api.identity)
        } label: {
            HStack(spacing: 6) {
                amount(title, cents)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("查看对应收支明细")
    }

    private func ledgerLink(_ title: String, previous: Bool = false) -> some View {
        NavigationLink {
            LedgerEntriesView(api: api, query: report.annualLedgerQuery(.cashflow, previous: previous)).id(api.identity)
        } label: {
            Label(title, systemImage: "list.bullet.rectangle").frame(minHeight: 44)
        }
    }
}
