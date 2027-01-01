import Foundation

/// The picker includes both days. The server stops at the next midnight, using a fixed UTC+8 offset.
struct FamilyExportRange: Equatable {
    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return value
    }()

    let fromDay, toDay: String
    let milliseconds: Range<Int64>

    init?(first: Date, last: Date) {
        let start = Self.calendar.startOfDay(for: first)
        guard let end = Self.calendar.date(byAdding: .day, value: 1, to: Self.calendar.startOfDay(for: last)),
              start < end, let from = Self.key(start), let to = Self.key(end) else { return nil }
        fromDay = from
        toDay = to
        milliseconds = Int64(start.timeIntervalSince1970 * 1000)..<Int64(end.timeIntervalSince1970 * 1000)
    }

    init?(fromDay: String, toDay: String) {
        guard let first = Self.midnight(fromDay), let end = Self.midnight(toDay) else { return nil }
        self.init(first: first, last: end.addingTimeInterval(-1))
    }

    var label: String {
        let last = Date(timeIntervalSince1970: Double(milliseconds.upperBound) / 1000 - 1)
        let through = Self.key(last) ?? fromDay
        return through == fromDay ? fromDay : "\(fromDay) 至 \(through)"
    }

    private static func key(_ date: Date) -> String? {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        guard parts.era == 1, let year = parts.year, year <= 9999, let month = parts.month, let day = parts.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func midnight(_ key: String) -> Date? {
        let fields = key.split(separator: "-").compactMap { Int($0) }
        guard key.utf8.count == 10, fields.count == 3,
              let date = calendar.date(from: DateComponents(year: fields[0], month: fields[1], day: fields[2])),
              Self.key(date) == key else { return nil }
        return date
    }
}

enum FamilyExportDelivery: String, Decodable {
    case started, interrupted, finished

    var label: String {
        switch self {
        case .started: return "已登记，结果待核对"
        case .interrupted: return "发送中断"
        case .finished: return "服务器已发送"
        }
    }
}

struct FamilyExportReceipt: Decodable {
    let userId, spaceId, grantId, operationId, fromDay, toDay: String
    let delivery: FamilyExportDelivery
    let rowCount: Int
}

enum FamilyExportError: Error {
    case scope, invalidFile
}

struct FamilyExportRequest: Equatable {
    static let columns = ["id", "date", "type", "amountCents", "accountName", "categoryName"]
    let scope: FamilyScope
    let range: FamilyExportRange
    let operationId: String

    init?(scope: FamilyScope, range: FamilyExportRange, operationId: String = UUID().uuidString.lowercased()) {
        guard scope.role == .owner, FamilyScope.isOperationID(operationId) else { return nil }
        self.scope = scope
        self.range = range
        self.operationId = operationId
    }

    var fields: [String: JSONValue] {
        ["fromDay": .string(range.fromDay), "toDay": .string(range.toDay), "columns": .array(Self.columns.map(JSONValue.string))]
    }

    func receipt(from download: FamilyDownload) throws -> FamilyExportReceipt {
        guard download.mimeType == "application/json", Self.noStore(download),
              let value = try? JSONDecoder().decode(FamilyExportReceipt.self, from: download.data),
              (0...9_007_199_254_740_991).contains(value.rowCount) else { throw FamilyExportError.invalidFile }
        guard value.userId == scope.userId, value.spaceId == scope.spaceId, value.grantId == scope.grantId,
              value.operationId == operationId, value.fromDay == range.fromDay, value.toDay == range.toDay
        else { throw FamilyExportError.scope }
        return value
    }

    func rowCount(in download: FamilyDownload) throws -> Int {
        let headers = download.headers
        guard download.mimeType == "text/csv", Self.noStore(download),
              headers["x-user-id"] == scope.userId, headers["x-space-id"] == scope.spaceId,
              headers["x-grant-id"] == scope.grantId, headers["x-operation-id"] == operationId else { throw FamilyExportError.scope }
        let header = "\u{FEFF}" + Self.columns.joined(separator: ",")
        guard download.data.starts(with: header.utf8) else { throw FamilyExportError.invalidFile }
        var csv = FamilyCSVReader(data: download.data, index: download.data.startIndex + header.utf8.count)
        return try csv.validate(days: range.milliseconds)
    }

    private static func noStore(_ download: FamilyDownload) -> Bool {
        download.headers["cache-control"]?.lowercased().split(separator: ",").contains {
            $0.trimmingCharacters(in: .whitespaces) == "no-store"
        } == true
    }
}

/// Read a row at a time. The shared encoder writes LF between rows, escapes double quotes
/// and may embed commas, quotes or CR/LF inside account and category names.
private struct FamilyCSVReader {
    let data: Data
    var index: Int

    mutating func validate(days: Range<Int64>) throws -> Int {
        var ids = Set<String>()
        var previous = days.lowerBound
        while index < data.endIndex {
            try Task.checkCancellation()
            try consume(10)
            let id = try field()
            try consume(44)
            let stamp = try number()
            try consume(44)
            let type = try field()
            try consume(44)
            let amount = try number()
            try consume(44)
            let account = try field()
            try consume(44)
            let category = try field()
            guard days.contains(stamp), stamp >= previous, type == "0" || type == "1",
                  (1...9_007_199_254_740_991).contains(amount), ids.insert(id).inserted,
                  Self.safeText(id), Self.safeText(account), Self.safeText(category) else { throw FamilyExportError.invalidFile }
            previous = stamp
        }
        return ids.count
    }

    private mutating func consume(_ byte: UInt8) throws {
        guard index < data.endIndex, data[index] == byte else { throw FamilyExportError.invalidFile }
        index += 1
    }

    private mutating func number() throws -> Int64 {
        let value = try field()
        guard let number = Int64(value), String(number) == value else { throw FamilyExportError.invalidFile }
        return number
    }

    private mutating func field() throws -> String {
        let quoted = index < data.endIndex && data[index] == 34
        if quoted { index += 1 }
        let start = index
        while index < data.endIndex {
            if index.isMultiple(of: 65536) { try Task.checkCancellation() }
            let byte = data[index]
            if byte == 34 {
                guard quoted else { throw FamilyExportError.invalidFile }
                if index + 1 == data.endIndex || data[index + 1] != 34 { break }
                index += 2
            } else if !quoted && (byte == 44 || byte == 10 || byte == 13) {
                break
            } else {
                index += 1
            }
        }
        guard let value = String(data: data[start..<index], encoding: .utf8) else { throw FamilyExportError.invalidFile }
        if quoted { try consume(34) }
        return value
    }

    private static func safeText(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first(where: {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        }) else { return false }
        return !"=+@-＝＋－＠".unicodeScalars.contains(first)
    }
}

struct FamilyAuditEvent: Decodable, Identifiable {
    let seq, createdAt: Int64
    let actorId, grantId, operationId: String?
    let event, resourceId: String
    let role: FamilyRole?
    let fromDay, toDay: String?
    let rowCount: Int?
    let delivery: FamilyExportDelivery?
    var id: Int64 { seq }

    var range: FamilyExportRange? {
        guard let fromDay, let toDay else { return nil }
        return FamilyExportRange(fromDay: fromDay, toDay: toDay)
    }

    var valid: Bool {
        guard (1...9_007_199_254_740_991).contains(seq), (0...253_402_300_799_999).contains(createdAt),
              !event.isEmpty, UUID(uuidString: resourceId) != nil,
              [actorId, grantId, operationId].compactMap({ $0 }).allSatisfy({ UUID(uuidString: $0) != nil }) else { return false }
        if event == "export" {
            return operationId == resourceId && actorId != nil && grantId != nil && delivery != nil && range != nil
                && (0...9_007_199_254_740_991).contains(rowCount ?? -1)
        }
        return fromDay == nil && toDay == nil && rowCount == nil && delivery == nil
    }

    func statusRequest(in scope: FamilyScope) -> FamilyExportRequest? {
        guard event == "export", actorId == scope.userId, grantId == scope.grantId,
              valid, let range, let operationId else { return nil }
        return FamilyExportRequest(scope: scope, range: range, operationId: operationId)
    }

    var title: String {
        switch event {
        case "created": return "创建账本"
        case "invite": return "发出邀请"
        case "revoke-invite": return "撤回邀请"
        case "decline-invite": return "拒绝邀请"
        case "join": return "加入账本"
        case "remove": return "移除成员"
        case "leave": return "退出账本"
        case "role": return "更改角色"
        case "transfer": return "发起所有权转让"
        case "cancel-transfer": return "撤回转让"
        case "decline-transfer": return "拒绝转让"
        case "accept-transfer": return "接收所有权"
        case "archive": return "归档账本"
        case "transaction-created": return "新增收支"
        case "transaction-updated": return "更正收支"
        case "transaction-deleted": return "删除收支"
        case "export": return "导出收支"
        case "disable-revoke": return "停用后撤销授权"
        case "disable-invite": return "停用后撤回邀请"
        case "restore-revoke": return "恢复后撤销授权"
        case "restored": return "恢复账本"
        default: return "其他操作"
        }
    }
}

struct FamilyAuditPage: Decodable {
    let items: [FamilyAuditEvent]
    let nextCursor: String?
}

struct FamilyAuditList {
    private(set) var items = [FamilyAuditEvent]()
    private(set) var nextCursor: String?

    mutating func apply(_ page: FamilyAuditPage, after cursor: String?) throws {
        guard page.items.count <= 50, cursor == nil || (cursor == nextCursor && !page.items.isEmpty),
              page.items.allSatisfy(\.valid) else { throw APIError.invalidResponse }
        var previous = cursor == nil ? nil : items.last?.seq
        for item in page.items {
            if let previous, previous <= item.seq { throw APIError.invalidResponse }
            previous = item.seq
        }
        if let next = page.nextCursor {
            guard page.items.count == 50, !next.isEmpty, next != cursor else { throw APIError.invalidResponse }
        }
        if cursor == nil { items = page.items }
        else { items += page.items }
        nextCursor = page.nextCursor
    }
}
