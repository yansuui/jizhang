import Foundation

/// Display formatting shared by the app and its widget extension. Money is rendered from integer
/// cents in both surfaces, so a widget can never disagree with the same value on screen.
enum LedgerFormat {
    private final class FormatterCache: @unchecked Sendable {
        static let shared = FormatterCache()

        private let lock = NSLock()
        private let shanghaiTimeZone = TimeZone(identifier: "Asia/Shanghai")
        private let gregorianCalendar = Calendar(identifier: .gregorian)
        private lazy var dateOnly = makeFormatter(format: "yyyy年M月d日", locale: "zh_CN")
        private lazy var dateTime = makeFormatter(format: "yyyy年M月d日 HH:mm", locale: "zh_CN")
        private lazy var timeOnly = makeFormatter(format: "HH:mm", locale: "en_US_POSIX")
        private lazy var dayKey = makeFormatter(format: "yyyy-MM-dd", locale: "en_US_POSIX")

        private func makeFormatter(format: String, locale: String) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: locale)
            formatter.calendar = gregorianCalendar
            formatter.timeZone = shanghaiTimeZone
            formatter.dateFormat = format
            return formatter
        }

        func formatDate(_ date: Date, time: Bool) -> String {
            lock.lock()
            defer { lock.unlock() }
            return (time ? dateTime : dateOnly).string(from: date)
        }

        func formatTimeOnly(_ date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return timeOnly.string(from: date)
        }

        func formatDayKey(_ date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return dayKey.string(from: date)
        }
    }

    static func money(_ cents: Int64) -> String {
        // Integer formatting avoids NumberFormatter's floating conversion for large cents.
        // magnitude also handles Int64.min without negating it and overflowing.
        let magnitude = cents.magnitude
        let whole = String(magnitude / 100)
        var groups: [String] = []
        var end = whole.endIndex
        while end > whole.startIndex {
            let start = whole.index(end, offsetBy: -3, limitedBy: whole.startIndex) ?? whole.startIndex
            groups.append(String(whole[start..<end]))
            end = start
        }
        let fraction = magnitude % 100
        return "¥" + (cents < 0 ? "-" : "") + groups.reversed().joined(separator: ",") + "." + (fraction < 10 ? "0" : "") + String(fraction)
    }

    /// Allow narrow labels to wrap at thousands separators. Keep plain money() for VoiceOver.
    static func wrappingMoney(_ cents: Int64) -> String {
        money(cents).replacingOccurrences(of: ",", with: ",\u{200B}")
    }

    static func date(_ milliseconds: Int64, time: Bool = false) -> String {
        FormatterCache.shared.formatDate(Date(timeIntervalSince1970: Double(milliseconds) / 1_000), time: time)
    }

    static func timeOnly(_ milliseconds: Int64) -> String {
        FormatterCache.shared.formatTimeOnly(Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    }

    static func dayKey(_ milliseconds: Int64) -> String {
        FormatterCache.shared.formatDayKey(Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    }

    /// Formats server `YYYY-MM` month keys consistently as `YYYY年M月` (e.g. `2026-12` → `2026年12月`).
    static func monthDisplay(_ rawMonth: String) -> String {
        let trimmed = rawMonth.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        guard parts.count == 2,
              parts[0].count == 4,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1...12).contains(month) else {
            return trimmed
        }
        return "\(year)年\(month)月"
    }

    /// Compact axis label for charts (e.g. `2026-07` → `7月`, or `26/1` when `showYear` is true).
    static func shortMonthDisplay(_ rawMonth: String, showYear: Bool = false) -> String {
        let trimmed = rawMonth.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        guard parts.count == 2,
              parts[0].count == 4,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1...12).contains(month) else {
            return trimmed
        }
        return showYear ? "\(year % 100)/\(month)" : "\(month)月"
    }

    static func ratio(bps: Int64) -> String {
        let amount = NSDecimalNumber(decimal: Decimal(bps) / 100)
        return amount.stringValue + "%"
    }

    static func accountType(_ type: Int) -> String {
        switch type {
        case 0: return "现金"
        case 1: return "储蓄卡"
        case 2: return "信用卡"
        case 3: return "支付宝"
        case 4: return "微信"
        default: return "其他账户"
        }
    }
}
