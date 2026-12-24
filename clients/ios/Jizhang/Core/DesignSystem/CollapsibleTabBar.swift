import Combine
import SwiftUI
import UIKit

extension JizhangTab: CaseIterable, Identifiable {
    static var allCases: [JizhangTab] { [.home, .bills, .plan, .assistant, .my] }

    var id: Self { self }

    var title: String {
        switch self {
        case .home: return "首页"
        case .bills: return "账单"
        case .plan: return "计划"
        case .assistant: return "AI 助手"
        case .my: return "我的"
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .bills: return "list.bullet.rectangle"
        case .plan: return "chart.pie"
        case .assistant: return "sparkles"
        case .my: return "person.crop.circle"
        }
    }

    var selectedSymbol: String {
        switch self {
        case .home: return "house.fill"
        case .bills: return "list.bullet.rectangle.fill"
        case .plan: return "chart.pie.fill"
        case .assistant: return "sparkles"
        case .my: return "person.crop.circle.fill"
        }
    }
}

/// Manages manual collapse/expand state and swipe thresholds for the floating bottom navigation bar.
@MainActor
final class FloatingTabBarState: ObservableObject {
    static let collapseDragThreshold: CGFloat = 24
    static let collapsePredictedThreshold: CGFloat = 44
    static let expandDragThreshold: CGFloat = -20
    static let expandPredictedThreshold: CGFloat = -36

    @Published private(set) var isCollapsed: Bool

    init(isCollapsed: Bool = false) {
        self.isCollapsed = isCollapsed
    }

    func collapse() {
        guard !isCollapsed else { return }
        isCollapsed = true
    }

    func expand() {
        guard isCollapsed else { return }
        isCollapsed = false
    }

    func toggle() {
        isCollapsed.toggle()
    }

    @discardableResult
    func handleVerticalDrag(translationY: CGFloat, predictedEndY: CGFloat) -> Bool {
        if !isCollapsed {
            if translationY >= Self.collapseDragThreshold || predictedEndY >= Self.collapsePredictedThreshold {
                isCollapsed = true
                return true
            }
        } else {
            if translationY <= Self.expandDragThreshold || predictedEndY <= Self.expandPredictedThreshold {
                isCollapsed = false
                return true
            }
        }
        return false
    }
}

/// Tracks software keyboard visibility so the floating bottom bar steps aside when typing.
@MainActor
final class KeyboardVisibilityObserver: ObservableObject {
    @Published private(set) var isVisible = false
    private var cancellables: Set<AnyCancellable> = []

    init(center: NotificationCenter = .default) {
        center.publisher(for: UIResponder.keyboardWillShowNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.isVisible = true }
            }
            .store(in: &cancellables)
        center.publisher(for: UIResponder.keyboardWillHideNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.isVisible = false }
            }
            .store(in: &cancellables)
    }
}

/// Manually collapsible Liquid Glass floating bottom navigation bar (iOS 26 native `.glassEffect`
/// with seamless iOS 17–18 frosted glass fallback). Supports one-tap collapse/expand as well as
/// swipe-down to collapse and swipe-up to expand.
@MainActor
struct JizhangFloatingTabBar: View {
    @Binding var selectedTab: JizhangTab
    @ObservedObject var state: FloatingTabBarState

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var glassNamespace
    @Namespace private var highlightNamespace
    @State private var dragOffset: CGFloat = 0

    static let expandedSafeAreaHeight: CGFloat = 68

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let animation = AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)

        JizhangGlassGroup(spacing: 10) {
            if state.isCollapsed {
                HStack {
                    Spacer(minLength: 0)
                    collapsedOrb(palette: palette, animation: animation)
                }
            } else {
                expandedBar(palette: palette, animation: animation)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .offset(y: dragOffset)
        .animation(animation, value: state.isCollapsed)
        .sensoryFeedback(.selection, trigger: selectedTab)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: state.isCollapsed)
    }

    private func expandedBar(palette: AppThemePalette, animation: Animation?) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(JizhangTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(animation) {
                            selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: isSelected ? tab.selectedSymbol : tab.symbol)
                                .font(.system(size: 17, weight: isSelected ? .semibold : .medium))
                                .symbolRenderingMode(.monochrome)
                            Text(tab.title)
                                .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(isSelected ? palette.onAccent : Color.primary.opacity(0.78))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .padding(.horizontal, 4)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.accent)
                                    .matchedGeometryEffect(id: "jizhang-active-tab", in: highlightNamespace)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
            .padding(4)
            .jizhangGlassSurface(in: Capsule(), interactive: true)
            .jizhangGlassID("jizhang-tab-capsule", in: glassNamespace)

            Button {
                withAnimation(animation) {
                    state.collapse()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
            }
            .buttonStyle(SpringCardButtonStyle(scale: 0.92))
            .jizhangGlassSurface(in: Circle(), interactive: true)
            .jizhangGlassID("jizhang-tab-toggle", in: glassNamespace)
            .accessibilityLabel("收缩底部导航栏")
            .accessibilityIdentifier("tab-bar-collapse-button")
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard value.translation.height > 0,
                          abs(value.translation.height) > abs(value.translation.width) else { return }
                    dragOffset = min(24, value.translation.height * 0.45)
                }
                .onEnded { value in
                    withAnimation(animation) {
                        dragOffset = 0
                        state.handleVerticalDrag(
                            translationY: value.translation.height,
                            predictedEndY: value.predictedEndTranslation.height
                        )
                    }
                }
        )
    }

    private func collapsedOrb(palette: AppThemePalette, animation: Animation?) -> some View {
        Button {
            withAnimation(animation) {
                state.expand()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: selectedTab.selectedSymbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 56, minHeight: 46)
            .contentShape(Capsule())
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.92))
        .jizhangGlassSurface(in: Capsule(), interactive: true)
        .jizhangGlassID("jizhang-tab-toggle", in: glassNamespace)
        .contextMenu {
            ForEach(JizhangTab.allCases) { tab in
                Button {
                    withAnimation(animation) {
                        selectedTab = tab
                    }
                } label: {
                    Label(tab.title, systemImage: selectedTab == tab ? tab.selectedSymbol : tab.symbol)
                }
            }
            Divider()
            Button {
                withAnimation(animation) {
                    state.expand()
                }
            } label: {
                Label("展开导航栏", systemImage: "chevron.up")
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    guard value.translation.height < 0,
                          abs(value.translation.height) > abs(value.translation.width) else { return }
                    dragOffset = max(-18, value.translation.height * 0.4)
                }
                .onEnded { value in
                    withAnimation(animation) {
                        dragOffset = 0
                        state.handleVerticalDrag(
                            translationY: value.translation.height,
                            predictedEndY: value.predictedEndTranslation.height
                        )
                    }
                }
        )
        .accessibilityLabel("展开底部导航栏，当前：\(selectedTab.title)")
        .accessibilityIdentifier("tab-bar-expand-button")
    }
}
