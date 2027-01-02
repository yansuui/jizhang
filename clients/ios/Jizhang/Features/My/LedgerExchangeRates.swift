import Foundation

private let exchangeLimit: Int64 = 9_007_199_254_740_991

struct LedgerExchangeBook: LedgerOnlineBook {
    typealias Write = LedgerExchangeWrite
    static let path = "/exchange-rates"
    static let title = "汇率换算"
    static let scale = ["JPY": 0, "CNY": 2, "USD": 2, "KWD": 3]

    let userId, today, baseCurrency: String
    let currencies: [String: Int]

    var valid: Bool {
        !userId.isEmpty && LedgerBillDates.validDay(today) && baseCurrency == "CNY" &&
            currencies == Self.scale
    }
}

struct LedgerExchangeAmount: Decodable, Equatable {
    let currency: String
    let minor: Int64

    var display: String {
        guard let places = LedgerExchangeBook.scale[currency] else { return "—" }
        var digits = String(minor.magnitude)
        while digits.count <= places { digits = "0" + digits }
        if places > 0 { digits.insert(".", at: digits.index(digits.endIndex, offsetBy: -places)) }
        return (minor < 0 ? "−" : "") + digits + " " + currency
    }
}

struct LedgerExchangeRate: Decodable, Equatable {
    let id, from, to, day, value, source: String
    let revision, recordedAt: Int64

    func valid(for input: LedgerExchangeInput) -> Bool {
        UUID(uuidString: id) != nil && (1...exchangeLimit).contains(revision) &&
            (0...exchangeLimit).contains(recordedAt) && day == input.day &&
            from == input.currency && from != "CNY" && to == "CNY" &&
            ["manual", "statement"].contains(source) && LedgerExchangeInput.validRate(value)
    }
}

struct LedgerExchangeInput: Equatable {
    var currency = "USD"
    var amount = "1"
    var date = Date()
    var rate = ""
    var source = "manual"

    var day: String { LedgerFormat.dayKey(LedgerBillDates.milliseconds(date)) }

    // Match the submitted decimal text to the server's original minor units,
    // without converting the amount or the rate through Double.
    private static func digits(_ text: String, places: Int) -> String? {
        guard !text.isEmpty, text.utf8.count <= 48 else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= places, parts[0].drop(while: { $0 == "0" }).count <= 16 else { return nil }
        return String(parts[0]) + fraction + String(repeating: "0", count: places - fraction.count)
    }

    static func validRate(_ text: String) -> Bool {
        guard let units = digits(text, places: 12) else { return false }
        return units.contains { $0 != "0" }
    }

    var original: LedgerExchangeAmount? {
        let negative = amount.hasPrefix("-")
        guard let places = LedgerExchangeBook.scale[currency], amount.utf8.count <= 48,
              let digits = Self.digits(negative ? String(amount.dropFirst()) : amount, places: places),
              let units = Int64(digits), units <= exchangeLimit else { return nil }
        return LedgerExchangeAmount(currency: currency, minor: negative ? -units : units)
    }

    func request(book: LedgerExchangeBook, previous: LedgerExchangeRate? = nil, revision: Int64? = nil) -> JSONValue? {
        guard book.valid, day <= book.today, LedgerBillDates.validDay(day), original != nil else { return nil }
        var fields: [String: JSONValue] = [
            "expectedUserId": .string(book.userId), "day": .string(day),
            "from": .string(currency), "amount": .string(amount)
        ]
        if let revision {
            guard rate.isEmpty, let previous, previous.valid(for: self),
                  revision > 0, revision <= previous.revision else { return nil }
            fields["ref"] = .object(["id": .string(previous.id), "revision": .integer(revision)])
        } else if !rate.isEmpty {
            guard currency != "CNY", Self.validRate(rate) else { return nil }
            fields["value"] = .string(rate)
        }
        return .object(fields)
    }
}

struct LedgerExchangePreview: Decodable {
    let userId, day: String
    let original: LedgerExchangeAmount
    let converted: LedgerExchangeAmount?
    let latest, selected: LedgerExchangeRate?
    let trialValue: String?

    func matches(_ input: LedgerExchangeInput, request: JSONValue) -> Bool {
        guard request["expectedUserId"] == .string(userId), day == input.day,
              original == input.original, trialValue == (input.rate.isEmpty ? nil : input.rate),
              latest?.valid(for: input) != false, selected?.valid(for: input) != false else { return false }
        if let revision = request["ref"]["revision"].intValue {
            guard let latest, let selected, request["ref"]["id"] == .string(latest.id),
                  selected.id == latest.id, selected.revision == revision, revision <= latest.revision,
                  revision != latest.revision || selected == latest else { return false }
        } else if trialValue != nil {
            guard selected == nil else { return false }
        } else if selected != latest { return false }
        if original.currency == "CNY" { return original == converted && latest == nil && trialValue == nil }
        if selected == nil && trialValue == nil && original.minor != 0 { return converted == nil }
        guard let converted, converted.currency == "CNY",
              (-exchangeLimit...exchangeLimit).contains(converted.minor) else { return false }
        return converted.minor == 0 || (converted.minor.signum() == original.minor.signum())
    }

    func confirmation(input: LedgerExchangeInput, book: LedgerExchangeBook) -> LedgerExchangeWrite? {
        guard let trialValue, let request = input.request(book: book), matches(input, request: request),
              ["manual", "statement"].contains(input.source) else { return nil }
        let id = UUID()
        return LedgerExchangeWrite(id: id, body: .object([
            "operationId": .string(id.uuidString.lowercased()), "expectedUserId": .string(userId),
            "day": .string(day), "from": .string(original.currency), "to": .string("CNY"),
            "value": .string(trialValue), "source": .string(input.source),
            "expectedRevision": .integer(latest?.revision ?? 0)
        ]))
    }
}

struct LedgerExchangeWrite: LedgerOnlineWrite {
    static let checkpointName = "exchange-rates.json"
    let id: UUID
    let body: JSONValue
    var targetsExisting: Bool { false }
    var path: String { LedgerExchangeBook.path }

    func matches(_ response: JSONValue) -> Bool {
        let rate = response["rate"]
        guard let prior = body["expectedRevision"].intValue, (0..<exchangeLimit).contains(prior),
              body["operationId"] == .string(operationID), response["request"] == body,
              response["revision"] == .integer(prior + 1), rate["revision"] == response["revision"],
              UUID(uuidString: rate["id"].stringValue ?? "") != nil else { return false }
        return ["from", "to", "day", "value", "source"].allSatisfy { rate[$0] == body[$0] }
    }

    func rejection(_ error: APIError) -> String? {
        if error.status == 400 && error.code == "VALIDATION" {
            return "未保存。请核对日期和汇率，已有的相同报价无需重复保存。"
        }
        if error.status == 409 && error.code == "CONFLICT" {
            return "账号或日价已变化，请重新读取后试算。"
        }
        return nil
    }
}
