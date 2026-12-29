import Foundation

enum HomeQuickAction: String, CaseIterable, Identifiable {
    case record, image, bills, plan, statistics, items
    var id: String { rawValue }
    static let defaults: [Self] = [.record, .image, .bills, .plan]
    var title: String {
        switch self {
        case .record: return "记一笔"
        case .image: return "识图"
        case .bills: return "账单"
        case .plan: return "计划"
        case .statistics: return "统计"
        case .items: return "物品"
        }
    }
    var symbol: String {
        switch self {
        case .record: return "plus.circle.fill"
        case .image: return "doc.text.viewfinder"
        case .bills: return "list.bullet.rectangle"
        case .plan: return "chart.pie"
        case .statistics: return "chart.bar.fill"
        case .items: return "shippingbox.fill"
        }
    }
    static func normalized(_ values: [Self]) -> [Self] {
        var seen = Set<String>()
        return Array(values.filter { seen.insert($0.rawValue).inserted }.prefix(4))
    }
}

struct HomeQuickActionsPreferences {
    let scope: String?
    var defaults: UserDefaults = .standard
    static func scope(server: URL, userID: String?) -> String? {
        guard let userID, !userID.isEmpty,
              let data = try? JSONEncoder().encode([server.absoluteString, userID]) else { return nil }
        return data.base64EncodedString()
    }
    private var key: String? { scope.map { "jizhang.home.actions." + $0 } }
    func load() -> [HomeQuickAction] {
        guard let key, let values = defaults.stringArray(forKey: key) else { return HomeQuickAction.defaults }
        let known = values.compactMap(HomeQuickAction.init(rawValue:))
        if !values.isEmpty && known.isEmpty { return HomeQuickAction.defaults }
        return HomeQuickAction.normalized(known)
    }
    func save(_ selection: [HomeQuickAction]) {
        guard let key else { return }
        defaults.set(HomeQuickAction.normalized(selection).map(\.rawValue), forKey: key)
    }
}
