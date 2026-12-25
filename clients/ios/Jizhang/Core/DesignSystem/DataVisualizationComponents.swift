import SwiftUI

struct SlidingFilterOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var id: Value { value }
}

enum SlidingFilterStyle {
    /// High-contrast solid black (or inverted white in dark mode) pill selector.
    case blackPill
    /// Bold label with animated theme-tinted underline indicator.
    case underline
}

/// Spring-animated horizontal filter bar with `matchedGeometryEffect` indicator.
struct SlidingFilterBar<Value: Hashable>: View {
    let options: [SlidingFilterOption<Value>]
    @Binding var selection: Value
    var style: SlidingFilterStyle = .blackPill
    var scrollable: Bool = true

    @Namespace private var namespace
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        Group {
            if scrollable {
                ScrollView(.horizontal, showsIndicators: false) {
                    row(palette: palette)
                }
            } else {
                row(palette: palette)
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func row(palette: AppThemePalette) -> some View {
        HStack(spacing: style == .blackPill ? 8 : 18) {
            ForEach(options) { option in
                let selected = selection == option.value
                Button {
                    withAnimation(AppMotion.resolveMotion(AppMotion.snappy, reduceMotion: reduceMotion)) {
                        selection = option.value
                    }
                } label: {
                    switch style {
                    case .blackPill:
                        Text(option.title)
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? palette.pillActiveForeground : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .frame(maxWidth: scrollable ? nil : .infinity, minHeight: 44)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(palette.pillActiveBackground)
                                        .matchedGeometryEffect(id: "active-pill", in: namespace)
                                } else {
                                    Capsule()
                                        .fill(palette.elevatedRow)
                                }
                            }
                            .contentShape(Capsule())

                    case .underline:
                        VStack(spacing: 6) {
                            Text(option.title)
                                .font(.subheadline.weight(selected ? .bold : .medium))
                                .foregroundStyle(selected ? .primary : .secondary)
                                .lineLimit(1)
                            ZStack {
                                Capsule()
                                    .fill(Color.clear)
                                    .frame(height: 3.5)
                                if selected {
                                    Capsule()
                                        .fill(palette.highlightBar)
                                        .frame(width: 22, height: 3.5)
                                        .matchedGeometryEffect(id: "active-underline", in: namespace)
                                }
                            }
                        }
                        .frame(minHeight: 44)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Progress bar with animated fill and optional downward-pointing cursor marker (`▼`).
struct CursorProgressBar: View {
    let progress: Double
    var tint: Color? = nil
    var height: CGFloat = 7
    var showCursor: Bool = true

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func normalizedProgress(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let clamped = Self.normalizedProgress(progress)
        let fillTint = palette.readableTint(tint ?? palette.highlightBar, on: palette.elevatedRow, minimumContrast: 3.2)

        VStack(alignment: .leading, spacing: showCursor ? 2 : 0) {
            if showCursor {
                GeometryReader { proxy in
                    if clamped > 0 {
                        let width = max(0, proxy.size.width)
                        let half = min(4, width / 2)
                        let x = min(width - half, max(half, width * clamped))
                        DownwardTriangle()
                            .fill(Color.primary.opacity(0.75))
                            .frame(width: 7, height: 4.5)
                            .position(x: x, y: 2.5)
                    }
                }
                .frame(height: 5)
            }
            GeometryReader { proxy in
                let width = max(0, proxy.size.width)
                let fillWidth = min(width, max(clamped > 0 ? height : 0, width * clamped))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.elevatedRow)
                    Capsule()
                        .fill(fillTint)
                        .frame(width: fillWidth)
                }
            }
            .frame(height: height)
        }
        .animation(AppMotion.resolveMotion(AppMotion.smooth, reduceMotion: reduceMotion), value: clamped)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("进度")
        .accessibilityValue("\(Int((clamped * 100).rounded()))%")
    }

    private struct DownwardTriangle: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

struct RatioSegment: Identifiable {
    let id: String
    let label: String
    let value: Double
    let detail: String
    let color: Color
}

/// Multi-color rounded horizontal stacked bar with vertical-bar legend rows.
struct SegmentedRatioBar: View {
    let segments: [RatioSegment]
    var barHeight: CGFloat = 12
    var showLegend: Bool = true
    var showPercentBadge: Bool = true

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func normalizedWeights(_ values: [Double]) -> [Double] {
        let sanitized = values.map { ($0.isFinite && $0 > 0) ? $0 : 0 }
        guard let maximum = sanitized.max(), maximum > 0 else { return [] }
        let scaled = sanitized.map { $0 / maximum }
        let total = scaled.reduce(0, +)
        return scaled.map { $0 / total }
    }

    nonisolated static func segmentWidths(weights: [Double], usableWidth: CGFloat) -> [CGFloat] {
        guard !weights.isEmpty, usableWidth.isFinite, usableWidth > 0 else { return Array(repeating: 0, count: weights.count) }
        let minSeg = min(6, usableWidth / CGFloat(weights.count))
        let remainder = max(0, usableWidth - minSeg * CGFloat(weights.count))
        return weights.map { minSeg + remainder * CGFloat(max(0, $0)) }
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let weights = Self.normalizedWeights(segments.map(\.value))
        let visiblePairs = zip(segments, weights).filter { $0.1 > 0 }

        VStack(alignment: .leading, spacing: 14) {
            GeometryReader { proxy in
                if visiblePairs.isEmpty {
                    Capsule()
                        .fill(palette.elevatedRow)
                } else {
                    let spacing: CGFloat = 3
                    let totalSpacing = spacing * CGFloat(max(0, visiblePairs.count - 1))
                    let usableWidth = max(0, proxy.size.width - totalSpacing)
                    let widths = Self.segmentWidths(weights: visiblePairs.map(\.1), usableWidth: usableWidth)
                    HStack(spacing: spacing) {
                        ForEach(Array(visiblePairs.enumerated()), id: \.element.0.id) { index, pair in
                            RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous)
                                .fill(palette.readableTint(pair.0.color, on: palette.elevatedRow, minimumContrast: 3.2))
                                .frame(width: widths[index])
                        }
                    }
                }
            }
            .frame(height: barHeight)
            .accessibilityHidden(true)
            .animation(AppMotion.resolveMotion(AppMotion.smooth, reduceMotion: reduceMotion), value: weights)

            if showLegend && !segments.isEmpty {
                let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                        let ratio = index < weights.count ? weights[index] : 0
                        HStack(alignment: .center, spacing: 8) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(palette.readableTint(segment.color, minimumContrast: 3.2))
                                .frame(width: 3.5)
                                .frame(minHeight: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(segment.label)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if showPercentBadge {
                                        Text(ratio.formatted(.percent.precision(.fractionLength(0))))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                            .layoutPriority(1)
                                    }
                                }
                                Text(segment.detail)
                                    .font(.footnote.weight(.semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("分段占比")
        .accessibilityValue(segments.enumerated().map { index, segment in
            let ratio = index < weights.count ? weights[index] : 0
            let detail = segment.detail.contains("•") ? "金额已隐藏" : segment.detail
            let percentage = showPercentBadge ? "，\(Int((ratio * 100).rounded()))%" : ""
            return "\(segment.label)，\(detail)\(percentage)"
        }.joined(separator: "；"))
    }
}

/// Foreground/background colors resolved together, so the capsule tint cannot silently
/// lower an otherwise readable label's contrast.
struct StatusBadgeColors {
    let ink: Color
    let fill: Color

    init(color: Color, palette: AppThemePalette) {
        ink = palette.readableTint(color, on: palette.elevatedRow, minimumContrast: 5.5)
        fill = ink.opacity(0.08)
    }
}

/// Compact pill with colored status dot inspired by Youshu's item status pills.
struct StatusBadgePill: View {
    let title: String
    let color: Color

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let colors = StatusBadgeColors(color: color, palette: palette)
        HStack(spacing: 5) {
            Circle()
                .fill(colors.ink)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(colors.ink)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(colors.fill, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

extension AppThemePalette {
    func itemStatusColor(_ status: LedgerItem.Status) -> Color {
        switch status {
        case .active: return incomeTint
        case .idle: return warningTint
        case .sold: return readableTint(chartPalette[2], minimumContrast: 4.5)
        case .retired: return Color.secondary
        }
    }
}
