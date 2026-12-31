import SwiftUI

private extension StatisticsSlice {
    func symbol(in icons: [String: String], kind: LedgerBillKind) -> String {
        guard let category else { return "ellipsis" }
        return LedgerCategoryVisuals.symbol(icon: icons[category.id], type: kind)
    }

    func fill(in palette: AppThemePalette) -> Color {
        guard palette.chartPalette.indices.contains(id) else { return palette.chartColor(at: id) }
        return palette.chartPalette[id]
    }
}

@MainActor struct StatisticsTreemap: View {
    let api: APIClient
    let report: LedgerStatisticsReport
    let kind: LedgerBillKind
    let palette: AppThemePalette
    let icons: [String: String]
    @Binding var expanded: Bool

    var body: some View {
        let items = kind == .expense ? report.expenseCategories : report.incomeCategories
        let slices = StatisticsSlice.make(items)
        GeometryReader { proxy in
            let rects = StatisticsSlice.rectangles(slices, size: proxy.size)
            ZStack(alignment: .topLeading) {
                ForEach(slices) { slice in
                    if rects.indices.contains(slice.id) {
                        let rect = rects[slice.id]
                        let size = CGSize(width: max(0, rect.width - 5), height: max(0, rect.height - 5))
                        cell(slice, size: size)
                            .frame(width: size.width, height: size.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .frame(height: slices.count <= 2 ? 185 : 340)
    }

    @ViewBuilder private func cell(_ slice: StatisticsSlice, size: CGSize) -> some View {
        if min(size.width, size.height) < 44 {
            RoundedRectangle(cornerRadius: 8).fill(slice.fill(in: palette)).accessibilityHidden(true)
        } else if let item = slice.category {
            let query = report.billQuery(categoryID: item.id, kind: kind)
            NavigationLink {
                BillsView(api: api, initialQuery: query)
            } label: {
                tile(slice, size: size)
            }
            .buttonStyle(SpringCardButtonStyle(scale: 0.985))
            .accessibilityLabel("\(item.categoryName)，\(LedgerFormat.money(item.amountCents))，\(percent(slice))，查看\(kind.title)明细")
        } else {
            Button { expanded = true } label: { tile(slice, size: size) }
                .buttonStyle(SpringCardButtonStyle(scale: 0.985))
                .accessibilityLabel("其余分类占比 \(percent(slice))，展开全部分类")
        }
    }

    private func percent(_ slice: StatisticsSlice) -> String {
        slice.share.formatted(.percent.precision(.fractionLength(1)))
    }

    private func tile(_ slice: StatisticsSlice, size: CGSize) -> some View {
        let color = slice.fill(in: palette)
        let ink = AppThemePalette.contrastingInk(on: color)
        let compact = size.width < 110 || size.height < 110
        let symbol = slice.symbol(in: icons, kind: kind)
        return VStack(alignment: .leading, spacing: 4) {
            if size.height >= 145 && size.width >= 65 {
                Image(systemName: symbol)
                    .font(.headline)
                    .frame(width: 34, height: 34)
                    .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            Text(slice.title).font(.subheadline.weight(.bold)).lineLimit(1)
            if let category = slice.category, size.height >= 85 {
                ViewThatFits(in: .horizontal) {
                    Text(StatisticsSlice.compactAmount(category.amountCents))
                        .font(.headline.weight(.bold)).fixedSize()
                    Text(StatisticsSlice.compactAmount(category.amountCents))
                        .font(.caption.weight(.bold)).fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }.monospacedDigit()
            }
            if size.height >= 64 {
                Text(percent(slice)).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .padding(compact ? 6 : 12)
        .frame(width: size.width, height: size.height, alignment: .bottomLeading)
        .foregroundStyle(ink)
        .background(alignment: .topTrailing) {
            if !compact {
                Image(systemName: symbol)
                    .font(.system(size: min(size.width, size.height) * 0.72))
                    .rotationEffect(.degrees(-12)).offset(x: 15, y: -9)
                    .foregroundStyle(ink.opacity(0.09))
            }
        }
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: compact ? 12 : 18, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// Normalized horizontal endpoints. The same width at both ends represents the same amount.
private struct StatisticsRibbon: Shape {
    let start: CGFloat
    let end: CGFloat
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        let a = rect.minX + rect.width * start
        let b = rect.minX + rect.width * end
        let w = rect.width * width
        var path = Path()
        path.move(to: CGPoint(x: a, y: rect.minY))
        path.addCurve(to: CGPoint(x: b, y: rect.maxY),
                      control1: CGPoint(x: a, y: rect.midY), control2: CGPoint(x: b, y: rect.midY))
        path.addLine(to: CGPoint(x: b + w, y: rect.maxY))
        path.addCurve(to: CGPoint(x: a + w, y: rect.minY),
                      control1: CGPoint(x: b + w, y: rect.midY), control2: CGPoint(x: a + w, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

@MainActor struct StatisticsFlowChart: View {
    let api: APIClient
    let report: LedgerStatisticsReport
    let palette: AppThemePalette
    let icons: [String: String]
    @Binding var expanded: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var flow: StatisticsFlow { StatisticsFlow(report.summary) }
    private var slices: [StatisticsSlice] { StatisticsSlice.make(report.expenseCategories) }

    var body: some View {
        LedgerCard {
            LedgerSectionHeading(title: "资金流向", subtitle: report.window.label)
            if flow.income == 0 && flow.expense == 0 {
                Label("这段时间没有收支", systemImage: "tray").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 10) {
                    if flow.deficit {
                        pair
                        split
                        metric("总支出", flow.expense, palette.expenseTint, large: true)
                    } else {
                        metric("总收入", flow.income, palette.incomeTint, large: true)
                        split
                        pair
                    }
                    if !slices.isEmpty {
                        branches
                        destinations
                    }
                }
                if flow.deficit {
                    Text("缺口为支出超过收入的金额。").font(.footnote).foregroundStyle(.secondary)
                }
                if let rate = report.displaySurplusRate {
                    retention(rate)
                }
            }
        }
    }

    private func retention(_ rate: Double) -> some View {
        let color = rate < 0 ? palette.expenseTint : palette.readableTint(palette.accent, minimumContrast: 4.5)
        let label = rate.formatted(.percent.precision(.fractionLength(1)))
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("结余率").font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                Text(label).font(.headline).monospacedDigit()
                    .foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            }
            if rate >= 0 {
                HStack(spacing: 2) {
                    ForEach(0..<50, id: \.self) { tick in
                        Capsule().fill(Double(tick) < (rate * 50).rounded() ? color : palette.cardBorder)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 13).accessibilityHidden(true)
            }
            Text("结余较上期" + report.changes.surplus.description)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private var pair: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            if flow.deficit {
                metric("收入", flow.income, palette.incomeTint)
                metric("缺口", flow.surplus, palette.expenseTint)
            } else {
                metric("结余", flow.surplus, palette.accent)
                metric("支出", flow.expense, palette.expenseTint)
            }
        }
    }

    private func metric(_ title: String, _ value: Int64, _ tint: Color, large: Bool = false) -> some View {
        let money = LedgerFormat.wrappingMoney(value).replacingOccurrences(of: "-", with: "")
        return VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(money)
                .font(large ? .title.bold() : .headline)
                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(palette.readableTint(tint, minimumContrast: 4.5))
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func ribbon(_ a: CGFloat, _ b: CGFloat, _ width: CGFloat, _ source: Color, _ target: Color) -> some View {
        StatisticsRibbon(start: a, end: b, width: width)
            .fill(LinearGradient(colors: [source.opacity(0.5), target.opacity(0.94)],
                                 startPoint: .top, endPoint: .bottom))
    }

    private var split: some View {
        let first = CGFloat(flow.firstShare) * 0.76
        let second = 0.76 - first
        let left = flow.deficit ? palette.incomeTint : palette.chartColor(at: 0)
        let right = palette.expenseTint
        return ZStack {
            if flow.deficit {
                ribbon(0, 0.12, first, left, right)
                ribbon(1 - second, 0.12 + first, second, right, right)
            } else {
                ribbon(0.12, 0, first, palette.incomeTint, left)
                ribbon(0.12 + first, 1 - second, second, palette.incomeTint, right)
            }
        }
        .frame(height: 94)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private var branches: some View {
        let items = slices
        let width: CGFloat = flow.deficit ? 0.76 : 0.76 * (1 - CGFloat(flow.firstShare))
        let origin: CGFloat = flow.deficit ? 0.12 : 1 - width
        let spacing = (1 - width) / CGFloat(max(1, items.count - 1))
        return ZStack {
            ForEach(items) { slice in
                let offset = CGFloat(items.prefix(slice.id).reduce(0.0) { $0 + $1.share }) * width
                let end = items.count == 1 ? (1 - width) / 2 : offset + CGFloat(slice.id) * spacing
                let shape = StatisticsRibbon(start: origin + offset, end: end, width: width * CGFloat(slice.share))
                categoryAction(slice) {
                    shape.fill(LinearGradient(colors: [palette.expenseTint.opacity(0.48), slice.fill(in: palette)],
                                              startPoint: .top, endPoint: .bottom))
                        .contentShape(shape)
                }
            }
        }
        .frame(height: 102).clipped().accessibilityHidden(true)
    }

    @ViewBuilder private func categoryAction<Content: View>(
        _ slice: StatisticsSlice, @ViewBuilder label: () -> Content
    ) -> some View {
        if let category = slice.category {
            let query = report.billQuery(categoryID: category.id, kind: .expense)
            NavigationLink {
                BillsView(api: api, initialQuery: query)
            } label: {
                label()
            }
            .buttonStyle(.plain)
        } else {
            Button { expanded = true } label: { label() }.buttonStyle(.plain)
        }
    }

    private var destinations: some View {
        let columns = [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 180 : 90), spacing: 6)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(slices) { slice in
                let share = slice.share.formatted(.percent.precision(.fractionLength(1)))
                let amount = slice.category.map { LedgerFormat.wrappingMoney($0.amountCents) } ?? share
                categoryAction(slice) { destination(slice, amount: amount) }
            }
        }
    }

    private func destination(_ slice: StatisticsSlice, amount: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: slice.symbol(in: icons, kind: .expense))
                    .foregroundStyle(AppThemePalette.contrastingInk(on: slice.fill(in: palette)))
                    .frame(width: 22, height: 22)
                    .background(slice.fill(in: palette), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
                Text(slice.title).lineLimit(2)
            }
            Text(amount).monospacedDigit().fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .padding(7).frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
