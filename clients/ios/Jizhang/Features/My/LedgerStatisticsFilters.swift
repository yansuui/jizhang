import SwiftUI

@MainActor struct LedgerStatisticsFilters: View {
    @Binding var filter: LedgerStatisticsFilter
    let accounts: [LedgerAccount]
    let clock: Date
    @State private var showsDates = false
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    private var currentYear: Int { LedgerBillDates.calendar.component(.year, from: clock) }
    private var currentMonth: Int { LedgerBillDates.calendar.component(.month, from: clock) }

    private var year: Int {
        switch filter.period {
        case .month(let key?): return Int(key.prefix(4)) ?? currentYear
        case .year(let year?): return year
        default: return currentYear
        }
    }

    private var month: Int {
        if case .month(let key?) = filter.period { return Int(key.suffix(2)) ?? currentMonth }
        return currentMonth
    }

    private var accountName: String {
        guard let id = filter.accountID else { return "全部账户" }
        return accounts.first { $0.id == id }?.name ?? "历史账户"
    }

    private func setMonth(_ month: Int, year: Int) {
        filter.period = .month(String(format: "%04d-%02d", year, month))
    }

    private func changeMode(_ mode: String) {
        switch mode {
        case "month":
            if filter.period.kind != mode { filter.period = .month(nil) }
        case "year": filter.period = .year(year)
        case "last30": filter.period = .last30
        default: showsDates = true
        }
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 6) {
            SlidingFilterBar(
                options: [SlidingFilterOption(value: "month", title: "月度"),
                          SlidingFilterOption(value: "year", title: "年度"),
                          SlidingFilterOption(value: "last30", title: "近30天"),
                          SlidingFilterOption(value: "custom", title: "自定义")],
                selection: Binding(get: { filter.period.kind }, set: changeMode),
                scrollable: dynamicType > .large
            )
            .padding(5)
            .background(palette.cardSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.cardBorder, lineWidth: 0.75))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    periodControls.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    accountMenu.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 0) {
                    periodControls
                    accountMenu
                }
            }
            .font(.subheadline.weight(.semibold))
            .tint(palette.readableTint(palette.accent, on: palette.canvas, minimumContrast: 4.5))
            .padding(.horizontal, 6)
        }
        .sheet(isPresented: $showsDates) {
            StatisticsDateSheet(period: $filter.period, clock: clock)
        }
    }

    @ViewBuilder private var periodControls: some View {
        switch filter.period {
        case .month, .year:
            let monthly = filter.period.kind == "month"
            let layout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Menu {
                    ForEach((2000...max(2000, currentYear)).reversed(), id: \.self) { choice in
                        Button {
                            if monthly {
                                setMonth(choice == currentYear ? min(month, currentMonth) : month, year: choice)
                            } else { filter.period = .year(choice) }
                        } label: {
                            if choice == year { Label(String(choice) + "年", systemImage: "checkmark") }
                            else { Text(String(choice) + "年") }
                        }
                    }
                } label: {
                    dropdown(String(year) + "年")
                }
                .accessibilityLabel("选择年份，当前\(String(year))年")
                if monthly {
                    Menu {
                        ForEach(1...(year == currentYear ? currentMonth : 12), id: \.self) { choice in
                            Button { setMonth(choice, year: year) } label: {
                                if choice == month { Label("\(choice)月", systemImage: "checkmark") }
                                else { Text("\(choice)月") }
                            }
                        }
                    } label: { dropdown("\(month)月") }
                    .accessibilityLabel("选择月份，当前\(month)月")
                }
                if year != currentYear || (monthly && month != currentMonth) {
                    Button(monthly ? "本月" : "本年") { filter.period = monthly ? .month(nil) : .year(nil) }
                        .frame(minHeight: 44)
                }
            }
        case .last30:
            Text("滚动 720 小时").foregroundStyle(.secondary)
        case .custom:
            Button { showsDates = true } label: {
                Label("调整起止日期", systemImage: "calendar").frame(minHeight: 44)
            }
        }
    }

    private var accountMenu: some View {
        Menu {
            Picker("统计账户", selection: $filter.accountID) {
                Text("全部账户").tag(String?.none)
                ForEach(accounts) { account in
                    Text(account.name + " · " + LedgerFormat.accountType(account.type)).tag(Optional(account.id))
                }
            }
        } label: {
            dropdown(accountName)
        }
        .accessibilityLabel("筛选账户，当前" + accountName)
    }

    private func dropdown(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.primary)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold))
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

@MainActor private struct StatisticsDateSheet: View {
    @Binding var period: LedgerStatisticsPeriod
    @State private var start: Date
    @State private var end: Date
    @Environment(\.dismiss) private var dismiss
    let clock: Date

    init(period: Binding<LedgerStatisticsPeriod>, clock: Date) {
        _period = period
        self.clock = clock
        let calendar = LedgerBillDates.calendar
        var first = calendar.dateInterval(of: .month, for: clock)?.start ?? clock
        var last = clock
        if case let .custom(start, end) = period.wrappedValue {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            first = formatter.date(from: start) ?? first
            last = formatter.date(from: end) ?? last
        }
        _start = State(initialValue: first)
        _end = State(initialValue: last)
    }

    var body: some View {
        let calendar = LedgerBillDates.calendar
        let earliest = calendar.date(from: DateComponents(year: 2000, month: 1, day: 1))!
        let range = LedgerStatisticsPeriod.range(start: start, end: end)
        NavigationStack {
            Form {
                Section {
                    DatePicker("开始日期", selection: $start, in: earliest...max(earliest, clock), displayedComponents: .date)
                    DatePicker("结束日期", selection: $end, in: earliest...max(earliest, clock), displayedComponents: .date)
                } footer: {
                    Text(range == nil ? "结束日期不能早于开始日期。" : "按北京时间统计，包含开始和结束当天。")
                }
                .jizhangThemedRow()
            }
            .jizhangThemedList()
            .navigationTitle("自定义区间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        if let range { period = range; dismiss() }
                    }.disabled(range == nil)
                }
            }
        }
        .environment(\.calendar, calendar)
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
