import Foundation

private let investmentLimit: Int64 = 9_007_199_254_740_991
private let investmentMinimumDate: Int64 = 946_684_800_000
private func amountOK(_ cents: Int64) -> Bool { (0...investmentLimit).contains(cents) }

enum InvestmentKind: String, Decodable, CaseIterable {
    case buy, sell, dividend, quote
    var trade: Bool { self == .buy || self == .sell }
    var title: String {
        switch self {
        case .buy: return "买入"
        case .sell: return "卖出"
        case .dividend: return "现金分红"
        case .quote: return "更新报价"
        }
    }
}

struct InvestmentEntry: Decodable, Identifiable {
    let revision, date: Int64
    let accountId, name: String
    let kind: InvestmentKind
    let quantityMicros, amountCents, feeCents, priceCents: Int64
    let remainingMicros, remainingCostCents, soldCostCents, cashCents, realizedCents: Int64
    var id: Int64 { revision }
}

struct InvestmentPosition: Decodable, Identifiable {
    let accountId, name: String
    let quantityMicros, costCents, feeCents, dividendCents, realizedCents, valueCents: Int64
    let priceCents, priceAt, marketValueCents, unrealizedCents, totalGainCents: Int64?
    let entries: [InvestmentEntry]
    var id: [String] { [accountId, name] }

    // Verify the server's rounded cost and price without converting cents or units to Double.
    private func roundedProduct(_ a: Int64, _ b: Int64, over denominator: Int64) -> Decimal {
        var exact = Decimal(a) * Decimal(b) / Decimal(denominator)
        var result: Decimal = 0
        NSDecimalRound(&result, &exact, 0, .plain)
        return result
    }

    func valid(at now: Int64) -> Bool {
        guard !name.isEmpty, !entries.isEmpty, amountOK(valueCents),
              [quantityMicros, costCents, feeCents, dividendCents].allSatisfy(amountOK),
              (-investmentLimit...investmentLimit).contains(realizedCents) else { return false }
        var units: Int64 = 0, cost: Int64 = 0, gains: Int64 = 0, fees: Int64 = 0, dividends: Int64 = 0
        var price: Int64?, quotedAt: Int64?
        var previous: (Int64, Int64) = (0, 0)
        for row in entries {
            guard row.accountId == accountId, row.name == name, row.revision > 0,
                  row.date >= investmentMinimumDate, row.date <= now, (row.date, row.revision) > previous,
                  [row.remainingMicros, row.remainingCostCents, row.quantityMicros, row.amountCents,
                   row.feeCents, row.priceCents, row.soldCostCents].allSatisfy(amountOK),
                  row.kind.trade == (row.quantityMicros > 0), (row.kind == .quote) == (row.amountCents == 0),
                  row.kind == .quote || row.priceCents == 0, row.kind.trade || row.feeCents == 0,
                  row.kind == .sell || row.soldCostCents == 0 else { return false }
            previous = (row.date, row.revision)
            let cash: Int64, gain: Int64
            switch row.kind {
            case .buy:
                units += row.quantityMicros
                cash = -row.amountCents - row.feeCents
                cost -= cash
                gain = 0
            case .sell:
                guard row.quantityMicros <= units, row.feeCents <= row.amountCents,
                      roundedProduct(cost, row.quantityMicros, over: units) == Decimal(row.soldCostCents) else { return false }
                units -= row.quantityMicros
                cost -= row.soldCostCents
                cash = row.amountCents - row.feeCents
                gain = cash - row.soldCostCents
                if units == 0 {
                    guard cost == 0 else { return false }
                    price = nil
                    quotedAt = nil
                }
            case .dividend:
                guard entries.first?.kind == .buy else { return false }
                cash = row.amountCents
                gain = cash
                dividends += cash
            case .quote:
                guard units > 0 else { return false }
                price = row.priceCents
                quotedAt = row.date
                cash = 0
                gain = 0
            }
            fees += row.feeCents
            gains += gain
            guard cash == row.cashCents, gain == row.realizedCents, cost == row.remainingCostCents,
                  units == row.remainingMicros, fees <= feeCents, dividends <= dividendCents,
                  (-investmentLimit...investmentLimit).contains(gains) else { return false }
        }
        guard units == quantityMicros, cost == costCents, fees == feeCents, dividends == dividendCents,
              gains == realizedCents, price == priceCents, quotedAt == priceAt else { return false }
        if price == nil && units > 0 {
            return valueCents == cost && marketValueCents == nil && unrealizedCents == nil && totalGainCents == nil
        }
        guard roundedProduct(units, price ?? 0, over: 1_000_000) == Decimal(valueCents) else { return false }
        return marketValueCents == valueCents && unrealizedCents == valueCents - cost &&
            totalGainCents == gains + valueCents - cost
    }
}

struct LedgerInvestmentBook: LedgerOnlineBook {
    typealias Write = LedgerInvestmentWrite
    static let path = "/investments"
    static let title = "投资收益"
    struct Account: Decodable, Identifiable {
        let id, name: String
        let updatedAt: Int64
        let disabled, includeInAssets: Bool
    }
    let userId: String
    let calculatedAt, revision: Int64
    let accounts: [Account]
    let items: [InvestmentPosition]
    let valueCents, costCents, realizedCents, dividendCents, feeCents: Int64
    let marketValueCents, unrealizedCents, totalGainCents: Int64?
    let missingPriceCount: Int

    var valid: Bool {
        let ids = Set(accounts.map(\.id))
        guard !userId.isEmpty, calculatedAt >= investmentMinimumDate, amountOK(revision),
              ids.count == accounts.count, !ids.contains(""), Set(items.map(\.id)).count == items.count,
              accounts.allSatisfy({ !$0.name.isEmpty && amountOK($0.updatedAt) }),
              [valueCents, costCents, feeCents, dividendCents].allSatisfy(amountOK),
              (-investmentLimit...investmentLimit).contains(realizedCents) else { return false }
        var values = valueCents, costs = costCents, fees = feeCents, dividends = dividendCents
        var gains: Decimal = 0
        var versions = Set<Int64>()
        for item in items {
            guard ids.contains(item.accountId), item.valid(at: calculatedAt) else { return false }
            for row in item.entries {
                guard row.revision <= revision, versions.insert(row.revision).inserted else { return false }
            }
            values -= item.valueCents
            costs -= item.costCents
            fees -= item.feeCents
            dividends -= item.dividendCents
            gains += Decimal(item.realizedCents)
            guard min(values, costs, fees, dividends) >= 0 else { return false }
        }
        guard versions.count == revision, gains == Decimal(realizedCents), values == 0, costs == 0,
              fees == 0, dividends == 0, items.filter({ $0.marketValueCents == nil }).count == missingPriceCount
        else { return false }
        if missingPriceCount > 0 {
            return marketValueCents == nil && unrealizedCents == nil && totalGainCents == nil
        }
        return marketValueCents == valueCents && unrealizedCents == valueCents - costCents &&
            totalGainCents == realizedCents + valueCents - costCents
    }
}

struct LedgerInvestmentWrite: LedgerOnlineWrite {
    static let checkpointName = "investments.json"
    let id: UUID
    let body: JSONValue
    var targetsExisting: Bool { false }
    var path: String { LedgerInvestmentBook.path }
    func matches(_ response: JSONValue) -> Bool {
        guard let revision = body["expectedRevision"].intValue, amountOK(revision) else { return false }
        return response["request"] == body && response["revision"] == .integer(revision + 1)
    }
    func rejection(_ error: APIError) -> String? {
        if error.status == 400 && error.code == "VALIDATION" {
            return "未保存。请核对金额、份额和时间，补录后卖出和报价时须有持仓，分红须有买入记录。"
        }
        if error.status == 409 && error.code == "CONFLICT" {
            return "账户或投资记录已变化，请刷新后重新核对。"
        }
        return nil
    }
}

struct LedgerInvestmentDraft {
    var kind: InvestmentKind = .buy
    var accountID = ""
    var name = ""
    var quantity = ""
    var amount = ""
    var fee = ""
    var date = Date()

    struct Invalid: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
        init(_ reason: String) { self.reason = reason }
    }

    static func units(_ micros: Int64) -> String {
        var fraction = String(format: "%06lld", micros % 1_000_000)
        while fraction.last == "0" { fraction.removeLast() }
        return String(micros / 1_000_000) + (fraction.isEmpty ? "" : "." + fraction)
    }

    static func micros(_ text: String) throws -> Int64 {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.count == 1 || parts[1].count <= 6 else { throw Invalid("份额须为正数，最多六位小数。") }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        let digits = String(parts[0]) + fraction + String(repeating: "0", count: 6 - fraction.count)
        guard let value = Int64(digits), (1...investmentLimit).contains(value) else { throw Invalid("请核对份额范围。") }
        return value
    }

    func write(book: LedgerInvestmentBook, now: Date = Date()) throws -> LedgerInvestmentWrite {
        guard let account = book.accounts.first(where: { $0.id == accountID && !$0.disabled }) else {
            throw Invalid("请选择启用中的结算账户。")
        }
        let instrument = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !instrument.isEmpty, instrument.utf16.count <= 80, instrument.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Invalid("请填写标的名称，最多 80 个字符。") }
        let time = LedgerBillDates.milliseconds(date)
        guard time >= investmentMinimumDate, date <= now else { throw Invalid("请选择 2000 年至当前的实际时间。") }
        let shares = kind.trade ? try Self.micros(quantity) : 0
        let money = try LedgerTransactionDraft.cents(amount, allowingZero: kind == .quote)
        let cost = kind.trade && !fee.isEmpty ? try LedgerTransactionDraft.cents(fee, allowingZero: true) : 0
        guard kind != .buy || cost <= investmentLimit - money, kind != .sell || cost <= money
        else { throw Invalid("请核对成交额和交易费。") }
        if kind != .buy {
            let position = book.items.first { $0.accountId == accountID && $0.name == instrument }
            guard let units = position?.entries.last(where: { $0.date <= time })?.remainingMicros,
                  kind == .dividend || units > 0, shares <= units else { throw Invalid("该时间的持仓不足，请核对份额和时间。") }
        }
        let id = UUID()
        return LedgerInvestmentWrite(id: id, body: .object([
            "operationId": .string(id.uuidString.lowercased()), "expectedUserId": .string(book.userId),
            "expectedRevision": .integer(book.revision), "accountId": .string(accountID),
            "expectedAccountUpdatedAt": .integer(account.updatedAt), "date": .integer(time),
            "kind": .string(kind.rawValue), "name": .string(instrument), "quantityMicros": .integer(shares),
            "amountCents": .integer(kind == .quote ? 0 : money), "feeCents": .integer(cost),
            "priceCents": .integer(kind == .quote ? money : 0)
        ]))
    }
}
