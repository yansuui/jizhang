import SwiftUI

/// Consistent themed canvas for secondary native Lists and Forms.
private struct ThemedListModifier: ViewModifier {
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = preset.palette(for: colorScheme)
        content
            .scrollContentBackground(.hidden)
            .background(palette.canvas)
            .tint(palette.accent)
    }
}

private struct ThemedRowModifier: ViewModifier {
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = preset.palette(for: colorScheme)
        content
            .listRowBackground(palette.cardSurface)
            .listRowSeparatorTint(palette.cardBorder)
    }
}

extension View {
    func jizhangThemedList() -> some View {
        modifier(ThemedListModifier())
    }

    func jizhangThemedRow() -> some View {
        modifier(ThemedRowModifier())
    }
}
