import SwiftUI

@MainActor struct StatisticsCalendar: View {
    let api: APIClient
    let report: LedgerStatisticsReport
    let palette: AppThemePalette
    @Binding var cursor: Int64?
    @Binding var selection: String?

    var body: some View {
        let month = StatisticsMonth(window: report.window, accountID: report.accountId, cursor: cursor)
        VStack(spacing: 12) {
            HStack {
                arrow(-1, target: month.previous)
                Spacer()
                Text(month.title).font(.headline)
                Spacer()
                arrow(1, target: month.next)
            }
            StatisticsMonthGrid(api: api, report: report, palette: palette, month: month, selection: $selection)
                .id(month.query)
        }
    }

    private func arrow(_ step: Int, target: Int64?) -> some View {
        Button {
            guard let target else { return }
            selection = nil
            cursor = target
        } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 44, height: 44)
                .background(palette.cardSurface, in: Circle())
        }
        .foregroundStyle(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .disabled(target == nil)
        .opacity(target == nil ? 0.3 : 1)
        .accessibilityLabel(step < 0 ? "上个月" : "下个月")
    }
}

@MainActor private struct StatisticsMonthGrid: View {
    let api: APIClient
    let report: LedgerStatisticsReport
    let palette: AppThemePalette
    let month: StatisticsMonth
    @Binding var selection: String?
    @StateObject private var summaries = LedgerResource<[String: LedgerDaySummary]>()
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 12) {
            if let error = summaries.error {
                LedgerErrorView(message: error, showingPrevious: false) { Task { await load() } }
            } else if let values = summaries.value {
                calendar(values)
            } else {
                LedgerLoadingView(title: "正在读取每日支出…")
            }
        }
        .task { await load() }
    }

    private func load() async {
        await summaries.load {
            let page: LedgerDaySummaryPage = try await api.request(month.path)
            return try month.summaries(page)
        }
    }

    @ViewBuilder private func calendar(_ values: [String: LedgerDaySummary]) -> some View {
        let peak = values.values.map(\.expenseCents).max() ?? 0
        let active = month.days.filter(\.included)
        let selected = active.first { $0.id == selection } ?? active.last { values[$0.id] != nil }
        if typeSize.isAccessibilitySize {
            LedgerCard {
                LedgerSectionHeading(title: "每日支出", subtitle: "点日期查看当天的支出账单")
                if values.isEmpty { Text("这段时间没有支出") }
                ForEach(active) { day in
                    if let entry = values[day.id] {
                        dayLink(day, summary: entry)
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4), count: 7)
                LazyVGrid(columns: columns, spacing: 5) {
                    ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { label in
                        Text(label).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(0..<month.firstWeekday, id: \.self) { _ in
                        Color.clear.frame(height: 44).accessibilityHidden(true)
                    }
                    ForEach(month.days) { day in
                        dayCell(day, amount: values[day.id]?.expenseCents ?? 0, peak: peak, selected: day.id == selected?.id)
                    }
                }
                legend(peak)
            }
            .padding(12)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            if let selected {
                let summary = values[selected.id]
                let query = month.query(for: selected)
                LedgerCard {
                    if let summary {
                        dayLink(selected, summary: summary)
                        StatisticsDayPreview(api: api, report: report, query: query, count: summary.count)
                            .id(query)
                    } else {
                        Text(LedgerFormat.date(selected.from) + "没有支出").font(.subheadline)
                    }
                }
            }
        }
    }

    private func heatColor(_ intensity: Double) -> Color {
        let tint = palette.chartPalette.first ?? palette.accent
        return intensity > 0 ? tint.opacity(0.14 + 0.86 * intensity) : palette.elevatedRow
    }

    private func legend(_ peak: Int64) -> some View {
        HStack(spacing: 4) {
            if peak > 0 {
                Text("单日最高 " + LedgerFormat.wrappingMoney(peak))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                HStack(spacing: 3) {
                    Text("少")
                    ForEach(0..<5, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(heatColor(Double(index) / 4)).frame(width: 11, height: 10)
                    }
                    Text("多")
                }
                .fixedSize().accessibilityHidden(true)
            } else {
                Text("这段时间没有支出")
                Spacer()
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func dayCell(_ day: StatisticsMonth.Day, amount: Int64, peak: Int64, selected: Bool) -> some View {
        let intensity = peak > 0 ? sqrt(Double(amount) / Double(peak)) : 0
        let fill = heatColor(intensity)
        let ink = palette.readableTint(.primary, on: fill, minimumContrast: 4.5)
        let name = LedgerFormat.date(day.from) + "，支出" + LedgerFormat.money(amount)
        return Button {
            selection = day.id
        } label: {
            VStack(spacing: 2) {
                Text(String(day.number)).font(.subheadline.weight(.semibold))
                if amount > 0 {
                    ViewThatFits(in: .horizontal) {
                        Text(String(StatisticsSlice.compactAmount(amount).dropFirst()))
                            .font(.caption2).monospacedDigit().fixedSize()
                        Circle().frame(width: 4, height: 4)
                    }
                } else if day.included {
                    Text("–").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(fill, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? ink : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .disabled(!day.included)
        .opacity(day.included ? 1 : 0.22)
        .accessibilityHidden(!day.included)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func dayLink(_ day: StatisticsMonth.Day, summary: LedgerDaySummary) -> some View {
        let query = month.query(for: day)
        return NavigationLink {
            BillsView(api: api, initialQuery: query)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LedgerFormat.date(day.from)).font(.subheadline.weight(.semibold))
                    Text("\(summary.count) 笔支出 · " + LedgerFormat.wrappingMoney(summary.expenseCents))
                        .font(.headline).monospacedDigit().foregroundStyle(palette.expenseTint)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看当天全部支出")
    }
}

@MainActor private struct StatisticsDayPreview: View {
    let api: APIClient
    let report: LedgerStatisticsReport
    let query: LedgerBillQuery
    let count: Int
    @StateObject private var rows = LedgerResource<[LedgerTransaction]>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = rows.error {
                LedgerErrorView(message: error, showingPrevious: false) { Task { await load() } }
            } else if let items = rows.value {
                ForEach(items) { item in
                    let name = report.expenseCategories.first { $0.id == item.categoryId }?.categoryName
                    HStack {
                        Text(LedgerFormat.timeOnly(item.date)).foregroundStyle(.secondary)
                        Text(item.note.isEmpty ? (name ?? "支出") : item.note).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(LedgerFormat.wrappingMoney(item.amountCents)).monospacedDigit()
                            .layoutPriority(1).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline)
                }
                if count > items.count {
                    Text("仅列最近三笔，点日期查看全部。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        await rows.load {
            let page: LedgerTransactionPage = try await api.request(query.path(limit: 3))
            try page.validate(expectedOffset: 0, expectedLimit: 3)
            guard page.total == count, page.items.count == min(count, 3),
                  let from = query.from, let to = query.to,
                  page.items.allSatisfy({ $0.type == .expense && $0.date >= from && $0.date < to &&
                      (query.accountId == nil || query.accountId == $0.accountId) }) else {
                throw LedgerDataError.changedPage
            }
            return page.items
        }
    }
}
