import SwiftUI

/// Shared icon and color resolver for server category metadata across bill rows, detail cards,
/// and both bookkeeping editor layouts.
enum LedgerCategoryVisuals {
    private static let fallbackSymbols = [
        "leaf.fill", "ticket.fill", "cart.fill", "wrench.and.screwdriver.fill",
        "book.closed.fill", "figure.walk", "camera.fill", "music.note.list"
    ]

    static func symbol(
        icon: String?,
        type: LedgerBillKind,
        categoryName: String? = nil,
        isRefund: Bool = false
    ) -> String {
        if isRefund { return "arrow.uturn.backward" }
        let normalized = icon?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch normalized {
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
        case "other":
            if let inferred = symbolFromCategoryName(categoryName) { return inferred }
            return "square.grid.2x2.fill"
        default:
            break
        }

        if let inferred = symbolFromCategoryName(categoryName) { return inferred }
        guard let categoryName, !categoryName.isEmpty else {
            return type == .income ? "arrow.down.left" : "arrow.up.right"
        }
        return fallbackSymbols[stableIndex(categoryName, count: fallbackSymbols.count)]
    }

    static func category(for transaction: LedgerTransaction, metadata: LedgerMetadata) -> LedgerCategory? {
        metadata.categories.first { $0.id == transaction.categoryId }
    }

    static func symbol(for transaction: LedgerTransaction, metadata: LedgerMetadata) -> String {
        let category = category(for: transaction, metadata: metadata)
        return symbol(icon: category?.icon, type: transaction.type, categoryName: category?.name,
                      isRefund: transaction.isRefund)
    }

    static func color(for transaction: LedgerTransaction, metadata: LedgerMetadata, palette: AppThemePalette) -> Color {
        guard let category = category(for: transaction, metadata: metadata) else {
            let semantic = transaction.type == .income ? palette.incomeTint : palette.expenseTint
            return palette.readableTint(semantic, on: palette.elevatedRow, minimumContrast: 4.0)
        }
        return color(hexInt: category.color,
                     fallbackIndex: stableIndex(category.id, count: palette.chartPalette.count),
                     palette: palette)
    }

    /// Resolves server hex metadata against the real unselected icon circle (elevatedRow).
    /// Selected tiles continue using this fill with the editor's existing `contrastingInk`.
    static func color(hexInt: Int64, fallbackIndex: Int, palette: AppThemePalette, on surface: Color? = nil) -> Color {
        let source: Color
        let rgb = UInt64(bitPattern: hexInt) & 0xFFFFFF
        if hexInt != 0, rgb != 0 {
            source = Color(red: Double((rgb >> 16) & 0xFF) / 255,
                           green: Double((rgb >> 8) & 0xFF) / 255,
                           blue: Double(rgb & 0xFF) / 255)
        } else {
            source = palette.chartColor(at: fallbackIndex)
        }
        return palette.readableTint(source, on: surface ?? palette.elevatedRow, minimumContrast: 4.5)
    }

    static func color(for category: LedgerCategory, index: Int, palette: AppThemePalette, on surface: Color? = nil) -> Color {
        color(hexInt: category.color, fallbackIndex: index, palette: palette, on: surface)
    }

    private static func symbolFromCategoryName(_ name: String?) -> String? {
        guard let name else { return nil }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        if value.contains("餐") || value.contains("饭") || value.contains("吃") || value.contains("火锅")
            || value.contains("外卖") || value.contains("food") || value.contains("meal") {
            return "fork.knife"
        }
        if value.contains("咖啡") || value.contains("饮料") || value.contains("coffee") || value.contains("drink") {
            return "cup.and.saucer.fill"
        }
        if value.contains("交通") || value.contains("打车") || value.contains("滴滴") || value.contains("地铁")
            || value.contains("公交") || value.contains("停车") || value.contains("transport") {
            return "car.fill"
        }
        if value.contains("房") || value.contains("租") || value.contains("住房") || value.contains("hotel")
            || value.contains("住宿") {
            return "house.fill"
        }
        if value.contains("水电") || value.contains("燃气") || value.contains("话费") || value.contains("utility") {
            return "bolt.fill"
        }
        if value.contains("购") || value.contains("商场") || value.contains("衣") || value.contains("淘宝")
            || value.contains("京东") || value.contains("shopping") {
            return "bag.fill"
        }
        if value.contains("娱乐") || value.contains("电影") || value.contains("游戏") || value.contains("音乐")
            || value.contains("entertainment") {
            return "gamecontroller.fill"
        }
        if value.contains("医") || value.contains("药") || value.contains("医院") || value.contains("health") {
            return "cross.case.fill"
        }
        if value.contains("教") || value.contains("学") || value.contains("培训") || value.contains("读书")
            || value.contains("education") {
            return "graduationcap.fill"
        }
        if value.contains("宠物") || value.contains("猫") || value.contains("狗") || value.contains("pet") {
            return "pawprint.fill"
        }
        if value.contains("旅行") || value.contains("旅游") || value.contains("机票") || value.contains("flight")
            || value.contains("travel") {
            return "airplane"
        }
        if value.contains("运动") || value.contains("健身") || value.contains("sport") || value.contains("fitness") {
            return "figure.run"
        }
        if value.contains("数码") || value.contains("手机") || value.contains("电脑") || value.contains("电子")
            || value.contains("digital") || value.contains("tech") {
            return "desktopcomputer"
        }
        if value.contains("工资") || value.contains("薪") || value.contains("salary") || value.contains("payroll") {
            return "banknote.fill"
        }
        if value.contains("收入") || value.contains("报销") || value.contains("返现") {
            return "banknote.fill"
        }
        if value.contains("奖金") || value.contains("红包") || value.contains("礼物") || value.contains("bonus") {
            return "gift.fill"
        }
        return nil
    }

    private static func stableIndex(_ value: String, count: Int) -> Int {
        guard count > 0 else { return 0 }
        var hash = 5381
        for scalar in value.unicodeScalars {
            hash = (hash &* 33) ^ Int(scalar.value)
        }
        return Int(hash.magnitude % UInt(count))
    }

}
