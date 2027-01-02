import Foundation

enum BillOCRSourceHint: String, Codable, Equatable {
    case wechat
    case alipay
    case bank
    case auto
}

struct BillOCRImagePayload: Codable, Equatable {
    let index: Int
    let ocrText: String
    let sourceHint: BillOCRSourceHint
}

/// Normalized top-left-origin bounding box (x: 0...1 left-to-right, y: 0...1 top-to-bottom).
struct BillOCRObservation: Equatable {
    let text: String
    let minX: Double
    let minY: Double
    let width: Double
    let height: Double
    let confidence: Float

    var centerY: Double { minY + height / 2 }
    var maxX: Double { minX + width }
}

enum BillOCRLayoutFormatter {
    static let maxTextLengthPerImage = 16_000

    /// Removes duplicate text blocks produced by overlapping slices of a long screenshot.
    static func deduplicateSliceObservations(_ observations: [BillOCRObservation]) -> [BillOCRObservation] {
        var kept: [BillOCRObservation] = []
        let sorted = observations.sorted { lhs, rhs in
            let tieTol = max(min(lhs.height, rhs.height) * 0.25, 0.0003)
            if abs(lhs.minY - rhs.minY) > tieTol { return lhs.minY < rhs.minY }
            return lhs.minX < rhs.minX
        }
        for candidate in sorted {
            let trimmed = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let yTol = max(candidate.height * 0.75, 0.0005)
            let xTol = 0.05
            let isDup = kept.contains { existing in
                abs(existing.centerY - candidate.centerY) <= yTol &&
                abs(existing.minX - candidate.minX) <= xTol &&
                normalizedForDedup(existing.text) == normalizedForDedup(trimmed)
            }
            if !isDup {
                kept.append(BillOCRObservation(
                    text: trimmed,
                    minX: candidate.minX,
                    minY: candidate.minY,
                    width: candidate.width,
                    height: candidate.height,
                    confidence: candidate.confidence
                ))
            }
        }
        return kept
    }

    /// Groups observations into visual rows and inserts ` | ` between distinct left/right columns.
    static func formatLines(_ rawObservations: [BillOCRObservation]) -> String {
        let observations = deduplicateSliceObservations(rawObservations)
        guard !observations.isEmpty else { return "" }

        let heights = observations.map(\.height).filter { $0 > 0 }.sorted()
        let medianHeight = heights.isEmpty ? 0.02 : heights[heights.count / 2]
        let rowTolerance = max(medianHeight * 0.6, 0.0005)

        var rows: [[BillOCRObservation]] = []
        let byY = observations.sorted { $0.centerY < $1.centerY }
        for obs in byY {
            if let lastIndex = rows.indices.last {
                let rowCenterY = rows[lastIndex].map(\.centerY).reduce(0, +) / Double(rows[lastIndex].count)
                if abs(obs.centerY - rowCenterY) <= rowTolerance {
                    rows[lastIndex].append(obs)
                    continue
                }
            }
            rows.append([obs])
        }

        let lines: [String] = rows.map { row in
            let ordered = row.sorted { $0.minX < $1.minX }
            var output = ordered[0].text
            for idx in 1..<ordered.count {
                let prev = ordered[idx - 1]
                let curr = ordered[idx]
                let gap = curr.minX - prev.maxX
                let separator = gap >= 0.12 ? " | " : " "
                output += separator + curr.text
            }
            return output
        }

        let joined = lines.joined(separator: "\n")
        if joined.count > maxTextLengthPerImage {
            return String(joined.prefix(maxTextLengthPerImage))
        }
        return joined
    }

    static func inferSourceHint(from text: String) -> BillOCRSourceHint {
        let lower = text.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace && $0 != "|" }
        let wechatMarkers = ["微信支付", "微信收款", "零钱通", "微信账单", "微信零钱", "扫二维码付款", "微信红包", "转账给"]
        if wechatMarkers.contains(where: { lower.contains($0) }) { return .wechat }

        let alipayMarkers = ["支付宝", "花呗", "余额宝", "蚂蚁", "支付宝账单", "亲情卡"]
        if alipayMarkers.contains(where: { lower.contains($0) }) { return .alipay }

        // A cropped WeChat voucher often retains the card name but loses the page title.
        if ["支付凭证", "付款凭证"].contains(where: lower.contains),
           ["收款方", "交易对象", "查看账单详情"].contains(where: lower.contains) { return .wechat }

        let bankMarkers = ["招商银行", "工商银行", "建设银行", "农业银行", "中国银行", "交通银行", "邮储银行", "平安银行", "中信银行", "浦发银行", "兴业银行", "广发银行", "民生银行", "信用卡", "储蓄卡", "借记卡", "云闪付", "银联"]
        if bankMarkers.contains(where: { lower.contains($0) }) { return .bank }

        return .auto
    }

    private static func normalizedForDedup(_ text: String) -> String {
        text.lowercased().components(separatedBy: .whitespacesAndNewlines).joined()
    }
}
