import Foundation

struct LedgerNetAssetHistoryFilter: Hashable {
    var months = 6
    var endMonth: String?
    var accountID: String?

    var fields: [(String, String)] {
        var values = [("months", String(months))]
        if let endMonth { values.append(("endMonth", endMonth)) }
        if let accountID { values.append(("accountId", accountID)) }
        return values
    }

    static func month(at milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000 + 28_800)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year!, parts.month!)
    }

    static func shifted(_ month: String, by offset: Int) -> String? {
        guard month.count == 7, month[month.index(month.startIndex, offsetBy: 4)] == "-",
              let year = Int(month.prefix(4)), let number = Int(month.suffix(2)),
              (2000...9999).contains(year), (1...12).contains(number) else { return nil }
        let index = year * 12 + number - 1 + offset
        guard (24_000..<120_000).contains(index) else { return nil }
        return String(format: "%04d-%02d", index / 12, index % 12 + 1)
    }
}

struct LedgerNetAssetHistory: Decodable {
    struct Totals: Decodable {
        let at: Int64
        let assetsCents: Int64
        let liabilitiesCents: Int64
        let netCents: Int64

        var valid: Bool {
            Self.safe(assetsCents) && Self.safe(liabilitiesCents) && Self.safe(netCents) &&
                assetsCents >= 0 && liabilitiesCents >= 0 && assetsCents - liabilitiesCents == netCents &&
                (0...253_402_300_800_000).contains(at)
        }
        static func safe(_ cents: Int64) -> Bool { (-9_007_199_254_740_991...9_007_199_254_740_991).contains(cents) }
    }
    struct Point: Decodable, Identifiable {
        let month: String
        let at: Int64
        let assetsCents: Int64
        let liabilitiesCents: Int64
        let netCents: Int64
        let complete: Bool
        var missingPriceCount: Int? = nil
        var id: String { month }
        var totals: Totals { Totals(at: at, assetsCents: assetsCents, liabilitiesCents: liabilitiesCents, netCents: netCents) }
    }
    struct Account: Decodable, Identifiable {
        let id: String
        let name: String
        let disabled: Bool
        let includeInAssets: Bool
    }
    struct Contribution: Decodable, Identifiable {
        let accountId: String
        let name: String
        let disabled: Bool
        let includeInAssets: Bool
        let openingBalanceEffectiveAt: Int64?
        let openingBalanceCents: Int64
        let closingBalanceCents: Int64
        let currentBalanceCents: Int64
        let changeCents: Int64
        var id: String { accountId }
    }
    let months: Int
    let endMonth: String
    let accountId: String?
    let timeZone: String
    let calculatedAt: Int64
    let basis: String
    let openingBalancePolicy: String
    let from: Int64
    let to: Int64
    let complete: Bool
    let warnings: [String]
    let availableAccounts: [Account]
    let opening: Totals
    let closing: Totals
    let asOfNow: Totals
    let current: Totals
    let changeCents: Int64
    let futureEntryCount: Int
    let futureNetCents: Int64
    let points: [Point]
    let contributions: [Contribution]

    /// Check the response contract; financial aggregates always remain server supplied.
    func validated(for filter: LedgerNetAssetHistoryFilter) throws -> Self {
        func require(_ condition: Bool) throws { if !condition { throw Validation.invalidResponse } }
        try require(filter.months == months && filter.accountID == accountId && (1...60).contains(months))
        try require((0...253_402_300_800_000).contains(calculatedAt))
        try require(endMonth == (filter.endMonth ?? LedgerNetAssetHistoryFilter.month(at: calculatedAt)))
        try require(timeZone == "Asia/Shanghai" && basis == "current-ledger-current-scope" && openingBalancePolicy == "unknown-date-carried-back")
        try require(from > 0 && to > from && to <= calculatedAt + 1 && opening.at == from - 1 && closing.at == to - 1)
        try require([opening, closing, asOfNow, current].allSatisfy(\.valid) && asOfNow.at == calculatedAt && current.at == calculatedAt)
        try require(Totals.safe(changeCents) && changeCents == closing.netCents - opening.netCents)
        try require(futureEntryCount >= 0 && Totals.safe(futureNetCents) && futureNetCents == current.netCents - asOfNow.netCents)
        try require(points.count == months && Set(points.map(\.month)).count == months)
        for (index, point) in points.enumerated() {
            try require((point.missingPriceCount ?? 0) >= 0)
            try require(point.totals.valid && point.complete == complete && point.at >= from && point.at < to)
            try require(point.month == LedgerNetAssetHistoryFilter.shifted(endMonth, by: index - months + 1))
            try require(point.month == LedgerNetAssetHistoryFilter.month(at: point.at))
            if index > 0 { try require(point.at > points[index - 1].at) }
        }
        try require(points.last?.netCents == closing.netCents && points.last?.assetsCents == closing.assetsCents && points.last?.liabilitiesCents == closing.liabilitiesCents && points.last?.at == closing.at)
        try require(Set(availableAccounts.map(\.id)).count == availableAccounts.count && Set(contributions.map(\.id)).count == contributions.count)
        let expected = Set(availableAccounts.filter { accountId == nil ? $0.includeInAssets : $0.id == accountId }.map(\.id))
        try require(Set(contributions.map(\.id)) == expected)
        if let accountId { try require(availableAccounts.contains { $0.id == accountId }) }
        try require(complete == contributions.isEmpty && (complete || !warnings.isEmpty))
        for row in contributions {
            try require(row.openingBalanceEffectiveAt == nil)
            try require([row.openingBalanceCents, row.closingBalanceCents, row.currentBalanceCents, row.changeCents].allSatisfy(Totals.safe))
            try require(row.changeCents == row.closingBalanceCents - row.openingBalanceCents)
        }
        return self
    }
    enum Validation: Error { case invalidResponse }
}
