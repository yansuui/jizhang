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
                .id(month.path)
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
    @ScaledMetric(relativeTo: .caption2) private var amountHeight: CGFloat = 17

    var body: some View {
        VStack(spacing: 12) {
            if let error = summaries.error {
                LedgerErrorView(message: error, showingPrevious: false) { Task { await load() } }
            } else if let values = summaries.value {
                calendar(values)
            } else {
                LedgerLoadingView(title: "正在读取每日收支…")
            }
        }
        .task { await load() }
    }

    private func load() async {
        await summaries.load {
            do {
                let page: LedgerDaySummaryPage = try await api.request(month.path)
                return try month.summaries(page)
            } catch let error as APIError where error.status == 404 {
                throw APIError(status: 404, code: "CALENDAR_UNAVAILABLE", message: "请升级服务端以查看每日收支和工资明细。")
            }
        }
    }

    @ViewBuilder private func calendar(_ values: [String: LedgerDaySummary]) -> some View {
        let peaks = (income: values.values.map(\.incomeCents).max() ?? 0,
                     expense: values.values.map(\.expenseCents).max() ?? 0)
        let active = month.days.filter(\.included)
        let selected = active.first { $0.id == selection } ?? active.last { values[$0.id] != nil }
        if typeSize.isAccessibilitySize {
            LedgerCard {
                LedgerSectionHeading(title: "每日收支", subtitle: "点日期查看当天的全部收支")
                if values.isEmpty { Text("这段时间没有收支") }
                ForEach(active) { day in
                    if let entry = values[day.id] {
                        dayLink(day, summary: entry)
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 3), count: 7)
                LazyVGrid(columns: columns, spacing: 5) {
                    ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { label in
                        Text(label).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(0..<month.firstWeekday, id: \.self) { _ in
                        Color.clear.frame(height: 44).accessibilityHidden(true)
                    }
                    ForEach(month.days) { day in
                        dayCell(day, summary: values[day.id], peaks: peaks, selected: day.id == selected?.id)
                    }
                }
                if values.isEmpty {
                    Text("这段时间没有收支").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        peakLabel("+ 收入最高", amount: peaks.income, tint: palette.incomeTint)
                        peakLabel("− 支出最高", amount: peaks.expense, tint: palette.expenseTint)
                    }
                    if max(peaks.income, peaks.expense) >= StatisticsCalendarAmount.abbreviationThreshold {
                        Text("万元及以上显示约数，点日期查看准确金额")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            if let selected {
                let summary = values[selected.id]
                let query = month.query(for: selected)
                LedgerCard {
                    if let summary {
                        dayLink(selected, summary: summary)
                        StatisticsDayPreview(api: api, report: report, query: query, summary: summary, palette: palette)
                            .id(query)
                    } else {
                        Text(LedgerFormat.date(selected.from) + "没有收支").font(.subheadline)
                    }
                }
            }
        }
    }

    private func peakLabel(_ title: String, amount: Int64, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(title).foregroundStyle(palette.readableTint(tint, minimumContrast: 4.5))
            Text(LedgerFormat.wrappingMoney(amount)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption.weight(.medium))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // Scale each direction independently so a salary cannot wash out everyday expenses.
    @ViewBuilder private func amountBadge(_ amount: Int64, peak: Int64, kind: LedgerBillKind) -> some View {
        if amount > 0, peak > 0 {
            let tint = kind == .income ? palette.incomeTint : palette.expenseTint
            let fill = tint.opacity(0.08 + 0.22 * sqrt(Double(amount) / Double(peak)))
            Text(StatisticsCalendarAmount.label(amount, kind: kind))
                .font(.caption2.weight(.semibold)).monospacedDigit()
                .fontWidth(.condensed)
                .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.55)
                .foregroundStyle(palette.readableTint(tint, on: fill, minimumContrast: 4.5))
                .padding(.horizontal, 1)
                .frame(maxWidth: .infinity)
                .frame(height: amountHeight)
                .background(fill, in: RoundedRectangle(cornerRadius: 5))
        } else {
            Color.clear.frame(height: amountHeight)
        }
    }

    private func dayCell(_ day: StatisticsMonth.Day, summary: LedgerDaySummary?,
                         peaks: (income: Int64, expense: Int64), selected: Bool) -> some View {
        let income = summary?.incomeCents ?? 0
        let expense = summary?.expenseCents ?? 0
        let name = LedgerFormat.date(day.from) + "，收入" + LedgerFormat.money(income) + "，支出" + LedgerFormat.money(expense)
        return Button {
            selection = day.id
        } label: {
            VStack(spacing: 2) {
                Text(String(day.number)).font(.subheadline.weight(.semibold)).monospacedDigit()
                amountBadge(income, peak: peaks.income, kind: .income)
                amountBadge(expense, peak: peaks.expense, kind: .expense)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? Color.primary : .clear, lineWidth: 1.5))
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
            LedgerEntriesView(api: api, query: query)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LedgerFormat.date(day.from) + " · \(summary.count) 笔").font(.subheadline.weight(.semibold))
                    Text("收入 " + LedgerFormat.wrappingMoney(summary.incomeCents))
                        .foregroundStyle(palette.incomeTint)
                    Text("支出 " + LedgerFormat.wrappingMoney(summary.expenseCents))
                        .foregroundStyle(palette.expenseTint)
                }
                .font(.headline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看当天全部收支")
    }
}

@MainActor private struct StatisticsDayPreview: View {
    let api: APIClient
    let report: LedgerStatisticsReport
    let query: LedgerEntriesQuery
    let summary: LedgerDaySummary
    let palette: AppThemePalette
    @StateObject private var rows = LedgerResource<[LedgerEntry]>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = rows.error {
                LedgerErrorView(message: error, showingPrevious: false) { Task { await load() } }
            } else if let items = rows.value {
                ForEach(items) { item in
                    row(item)
                }
                if summary.count > items.count {
                    Text("仅列最近三笔，点日期查看全部。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func row(_ item: LedgerEntry) -> some View {
        let income = item.direction == .income
        let amount = (income ? "+" : "−") + LedgerFormat.wrappingMoney(item.amountCents)
        return HStack {
            Text(LedgerFormat.timeOnly(item.date)).foregroundStyle(.secondary)
            Text(title(item)).lineLimit(1)
            Spacer(minLength: 6)
            Text(amount).monospacedDigit().foregroundStyle(income ? palette.incomeTint : palette.expenseTint)
                .layoutPriority(1).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }

    private func title(_ item: LedgerEntry) -> String {
        if item.kind == .salary || item.kind == .refund { return item.kind.title }
        if !item.note.isEmpty { return item.note }
        let categories = item.direction == .income ? report.incomeCategories : report.expenseCategories
        guard case .bill(let id, _) = item.destination else { return item.kind.title }
        return categories.first { $0.id == id }?.categoryName ?? item.kind.title
    }

    private func load() async {
        await rows.load {
            let page: LedgerEntriesPage = try await api.request(query.path(limit: 3))
            return try summary.preview(page, for: query)
        }
    }
}
