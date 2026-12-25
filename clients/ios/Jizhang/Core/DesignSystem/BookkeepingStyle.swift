import Foundation
import SwiftUI

/// User-selectable bookkeeping editor layout persisted in `UserDefaults.standard`.
enum BookkeepingEditorStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Mode A: Category icon grid + docked calculator keypad (classic fast bookkeeping).
    case keypad
    /// Mode B: Youshu rounded cards + native system decimal keyboard.
    case cardForm

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keypad: return "速记键盘"
        case .cardForm: return "卡片表单"
        }
    }

    var subtitle: String {
        switch self {
        case .keypad: return "图标分类网格 + 底部内置计算器键盘，支持连续记账"
        case .cardForm: return "有数圆角卡片 + 系统数字键盘，编辑核对一眼看全"
        }
    }

    var symbol: String {
        switch self {
        case .keypad: return "number.square.fill"
        case .cardForm: return "rectangle.grid.1x2.fill"
        }
    }

    var toggled: BookkeepingEditorStyle {
        self == .keypad ? .cardForm : .keypad
    }
}

@MainActor
final class BookkeepingStyleStore: ObservableObject {
    static let storageKey = "jizhang.editor.style"
    static let shared = BookkeepingStyleStore()

    @Published var style: BookkeepingEditorStyle {
        didSet {
            guard style != oldValue else { return }
            defaults.set(style.rawValue, forKey: Self.storageKey)
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.storageKey),
           let saved = BookkeepingEditorStyle(rawValue: raw) {
            self.style = saved
        } else {
            self.style = .keypad
        }
    }
}

/// Settings page allowing the user to preview and switch between Mode A (Keypad) and Mode B (Card Form).
@MainActor
struct BookkeepingStyleSettingsView: View {
    @ObservedObject var store: BookkeepingStyleStore
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("选择你最顺手的「记一笔」界面风格。两种模式共用完全一致的账务校验与退款快捷关联，也可以在记账页右上角随时切换。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                ForEach(BookkeepingEditorStyle.allCases) { option in
                    styleCard(option, palette: palette)
                }
            }
            .padding(18)
        }
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("记账界面风格")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: store.style)
    }

    private func styleCard(_ option: BookkeepingEditorStyle, palette: AppThemePalette) -> some View {
        let selected = store.style == option
        return Button {
            withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) {
                store.style = option
            }
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: option.symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(selected ? palette.onAccent : palette.accent)
                        .frame(width: 40, height: 40)
                        .background(
                            selected ? palette.accent : palette.accentSoft,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(option.title)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.primary)
                            if option == .keypad {
                                StatusBadgePill(title: "推荐", color: palette.accent)
                            }
                        }
                        Text(option.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? palette.accent : Color.secondary.opacity(0.45))
                }

                miniWireframe(for: option, palette: palette)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(selected ? palette.accent : palette.cardBorder, lineWidth: selected ? 2 : 0.75)
            )
            .shadow(color: .black.opacity(palette.isDark ? 0.24 : 0.05), radius: 14, y: 6)
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.98, haptic: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.title)
        .accessibilityValue(option.subtitle)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("切换记账界面风格，不改变账务规则")
    }

    @ViewBuilder
    private func miniWireframe(for option: BookkeepingEditorStyle, palette: AppThemePalette) -> some View {
        switch option {
        case .keypad:
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    ForEach(0..<4, id: \.self) { idx in
                        Circle()
                            .fill(palette.chartColor(at: idx).opacity(0.22))
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .strokeBorder(idx == 0 ? palette.accent : .clear, lineWidth: 1.5)
                            )
                    }
                    Spacer()
                    Text("¥ 36.50")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(palette.expenseTint)
                }
                HStack(spacing: 5) {
                    ForEach(["7", "8", "9", "+"], id: \.self) { key in
                        Text(key)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(key == "+" ? palette.accent : .secondary)
                            .frame(maxWidth: .infinity, minHeight: 22)
                            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                HStack(spacing: 5) {
                    ForEach(["4", "5", "6"], id: \.self) { key in
                        Text(key)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 22)
                            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 6))
                    }
                    Text("保存")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(palette.pillActiveForeground)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .background(palette.pillActiveBackground, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(10)
            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .cardForm:
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("¥ 128.00")
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(palette.expenseTint)
                    Spacer()
                    Capsule().fill(palette.accentSoft).frame(width: 44, height: 14)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { idx in
                        RoundedRectangle(cornerRadius: 8)
                            .fill(palette.cardSurface)
                            .frame(height: 22)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(palette.chartColor(at: idx).opacity(0.18))
                                    .padding(4)
                            )
                    }
                }

                RoundedRectangle(cornerRadius: 10)
                    .fill(palette.accent)
                    .frame(height: 24)
                    .overlay(
                        Text("保存账单")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.onAccent)
                    )
            }
            .padding(10)
            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}
