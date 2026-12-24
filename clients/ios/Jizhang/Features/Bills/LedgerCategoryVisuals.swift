import SwiftUI

/// Shared icon and color resolver for server category metadata across bill rows, detail cards,
/// and both bookkeeping editor layouts.
enum LedgerCategoryVisuals {
    static func symbol(icon: String?, type: LedgerBillKind, isRefund: Bool = false) -> String {
        if isRefund { return "arrow.uturn.backward" }
        switch icon?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "food", "dining", "meal": return "fork.knife"
        case "coffee", "drink": return "cup.and.saucer.fill"
        case "transport", "car", "commute": return "car.fill"
        case "housing", "home", "rent": return "house.fill"
        case "shopping", "bag", "clothes": return "bag.fill"
        case "entertainment", "game", "fun": return "gamecontroller.fill"
        case "salary", "payroll": return "banknote.fill"
        case "bonus", "gift", "redpacket": return "gift.fill"
        case "medical", "health", "hospital": return "cross.case.fill"
        case "education", "study", "book": return "graduationcap.fill"
        case "pet", "pets": return "pawprint.fill"
        case "refund": return "arrow.uturn.backward"
        case "work", "office", "parttime": return "briefcase.fill"
        case "travel", "flight", "trip": return "airplane"
        case "sport", "fitness", "gym": return "figure.run"
        case "digital", "electronics", "tech": return "desktopcomputer"
        case "beauty", "cosmetics": return "sparkles"
        case "investment", "finance", "stock": return "chart.line.uptrend.xyaxis"
        case "utility", "bill", "phone": return "bolt.fill"
        default:
            return type == .income ? "arrow.down.left" : "arrow.up.right"
        }
    }

    static func symbol(for transaction: LedgerTransaction, metadata: LedgerMetadata) -> String {
        let icon = metadata.categories.first { $0.id == transaction.categoryId }?.icon
        return symbol(icon: icon, type: transaction.type, isRefund: transaction.isRefund)
    }

    /// Parses a positive 24-bit RGB integer (`0xRRGGBB`) returned by the server into a SwiftUI `Color`,
    /// falling back to the active theme's chart palette when unset or out of range.
    static func color(hexInt: Int64, fallbackIndex: Int, palette: AppThemePalette) -> Color {
        guard hexInt > 0, hexInt <= 0xFFFFFF else {
            return palette.chartColor(at: fallbackIndex)
        }
        let r = Double((hexInt >> 16) & 0xFF) / 255.0
        let g = Double((hexInt >> 8) & 0xFF) / 255.0
        let b = Double(hexInt & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    static func color(for category: LedgerCategory, index: Int, palette: AppThemePalette) -> Color {
        color(hexInt: category.color, fallbackIndex: index, palette: palette)
    }
}
