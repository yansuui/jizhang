import ActivityKit
import SwiftUI
import WidgetKit

struct AssistantImageLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AssistantImageActivityAttributes.self) { context in
            AssistantImageLockScreenView(state: context.state)
                .widgetURL(URL(string: "jizhang://assistant"))
                .containerBackground(for: .widget) { Color.clear }
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.phase.symbol)
                        .contentTransition(.symbolEffect(.replace))
                        .animation(.easeInOut(duration: 0.8), value: context.state.phase)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let percent = context.state.percent {
                        Text("\(percent)%")
                            .font(.caption.monospacedDigit())
                            .contentTransition(.numericText())
                            .animation(.easeInOut(duration: 0.8), value: percent)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.phase.title)
                        .font(.headline)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.8), value: context.state.phase)
                }
            } compactLeading: {
                Image(systemName: context.state.phase.symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.easeInOut(duration: 0.8), value: context.state.phase)
                    .accessibilityLabel(context.state.phase.title)
            } compactTrailing: {
                if let percent = context.state.percent {
                    Text("\(percent)%")
                        .font(.caption2.monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(.easeInOut(duration: 0.8), value: percent)
                }
            } minimal: {
                Image(systemName: context.state.phase.symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.easeInOut(duration: 0.8), value: context.state.phase)
                    .accessibilityLabel(context.state.phase.title)
            }
            .widgetURL(URL(string: "jizhang://assistant"))
            .keylineTint(.accentColor)
        }
    }
}

private struct AssistantImageLockScreenView: View {
    let state: AssistantImageActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: state.phase.symbol)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(state.phase.title)
                    .font(.headline)
                    .lineLimit(1)
                if let percent = state.percent {
                    Text("\(percent)%")
                        .font(.subheadline.monospacedDigit())
                        .contentTransition(.numericText())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .animation(.easeInOut(duration: 0.8), value: state.phase)
        .animation(.easeInOut(duration: 0.8), value: state.percent)
    }
}
