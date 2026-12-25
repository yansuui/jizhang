import ActivityKit
import SwiftUI
import WidgetKit

struct AssistantImageLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AssistantImageActivityAttributes.self) { context in
            AssistantImageLockScreenView(state: context.state)
                .widgetURL(URL(string: "jizhang://assistant"))
        } dynamicIsland: { context in
            // Dynamic Island is always a black surface, independent of the app's appearance.
            let palette = AppTheme.sharedWidgetPreset().palette(for: .dark)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AssistantImageActivitySymbol(state: context.state, palette: palette, background: .black)
                        .font(.title3)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    AssistantImageActivityStatus(state: context.state, palette: palette)
                        .font(.caption.weight(.semibold))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    AssistantImageActivityTitle(state: context.state)
                }
            } compactLeading: {
                AssistantImageActivitySymbol(state: context.state, palette: palette, background: .black)
                    .accessibilityLabel(context.state.phase.title)
            } compactTrailing: {
                AssistantImageActivityStatus(state: context.state, palette: palette)
                    .font(.caption2.weight(.semibold))
            } minimal: {
                AssistantImageActivitySymbol(state: context.state, palette: palette, background: .black)
                    .accessibilityLabel(context.state.phase.title)
            }
            .widgetURL(URL(string: "jizhang://assistant"))
            .keylineTint(palette.readableTint(palette.accent, on: .black, minimumContrast: 4.5))
            .contentMargins(.horizontal, 8, for: .compactLeading)
            .contentMargins(.horizontal, 8, for: .compactTrailing)
            .contentMargins(.all, 12, for: .expanded)
            .contentMargins(.horizontal, 6, for: .minimal)
        }
    }
}

private struct AssistantImageLockScreenView: View {
    let state: AssistantImageActivityAttributes.ContentState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = AppTheme.sharedWidgetPreset().palette(for: colorScheme)
        HStack(spacing: 12) {
            AssistantImageActivitySymbol(state: state, palette: palette, background: palette.cardSurface)
                .font(.title3)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(state.phase.title)
                    .font(.headline)
                    .foregroundStyle(AppThemePalette.contrastingInk(on: palette.cardSurface))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let percent = state.percent {
                    Text("上传进度 \(percent)%")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(AssistantImageActivityPresentation.phaseTint(
                            state.phase, palette: palette, on: [palette.cardSurface]
                        ))
                        .contentTransition(reduceMotion ? .identity : .numericText())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 64)
        .activityBackgroundTint(palette.cardSurface)
        .activitySystemActionForegroundColor(palette.readableTint(
            palette.accent, on: palette.cardSurface, minimumContrast: 4.5
        ))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AssistantImageActivityPresentation.accessibilityLabel(for: state))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state.percent)
    }
}

private struct AssistantImageActivitySymbol: View {
    let state: AssistantImageActivityAttributes.ContentState
    let palette: AppThemePalette
    let background: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: state.phase.symbol)
            .activitySymbolRendering()
            .foregroundStyle(AssistantImageActivityPresentation.phaseTint(
                state.phase, palette: palette, on: [background]
            ))
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state.phase)
    }
}

private struct AssistantImageActivityStatus: View {
    let state: AssistantImageActivityAttributes.ContentState
    let palette: AppThemePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(AssistantImageActivityPresentation.compactText(for: state))
            .monospacedDigit()
            .foregroundStyle(AssistantImageActivityPresentation.phaseTint(state.phase, palette: palette, on: [.black]))
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .fixedSize(horizontal: true, vertical: false)
            .contentTransition(reduceMotion ? .identity : .numericText())
            .accessibilityLabel(AssistantImageActivityPresentation.accessibilityLabel(for: state))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state)
    }
}

private struct AssistantImageActivityTitle: View {
    let state: AssistantImageActivityAttributes.ContentState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(state.phase.title)
            .font(.headline)
            .foregroundStyle(.white)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state.phase)
    }
}

private extension Image {
    @ViewBuilder
    func activitySymbolRendering() -> some View {
        if #available(iOS 18.0, *) {
            renderingMode(.template).widgetAccentedRenderingMode(.accented)
        } else {
            renderingMode(.template)
        }
    }
}
