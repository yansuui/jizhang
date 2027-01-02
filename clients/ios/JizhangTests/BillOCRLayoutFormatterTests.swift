import XCTest
@testable import Jizhang

final class BillOCRLayoutFormatterTests: XCTestCase {
    func testGroupsTwoColumnWeChatRowsWithPipeSeparator() {
        let obs: [BillOCRObservation] = [
            BillOCRObservation(text: "瑞幸咖啡（万象城店）", minX: 0.12, minY: 0.10, width: 0.40, height: 0.025, confidence: 0.99),
            BillOCRObservation(text: "-19.90", minX: 0.78, minY: 0.102, width: 0.16, height: 0.024, confidence: 0.99),
            BillOCRObservation(text: "12月20日 09:15", minX: 0.12, minY: 0.14, width: 0.25, height: 0.020, confidence: 0.98),
            BillOCRObservation(text: "滴滴出行", minX: 0.12, minY: 0.22, width: 0.20, height: 0.025, confidence: 0.99),
            BillOCRObservation(text: "-42.00", minX: 0.78, minY: 0.221, width: 0.16, height: 0.024, confidence: 0.99),
        ]

        let formatted = BillOCRLayoutFormatter.formatLines(obs)
        XCTAssertEqual(
            formatted,
            "瑞幸咖啡（万象城店） | -19.90\n12月20日 09:15\n滴滴出行 | -42.00"
        )
    }

    func testDeduplicatesOverlappingLongScreenshotSlices() {
        let obs: [BillOCRObservation] = [
            BillOCRObservation(text: "美团外卖", minX: 0.10, minY: 0.495, width: 0.20, height: 0.012, confidence: 0.98),
            BillOCRObservation(text: "美团外卖", minX: 0.105, minY: 0.497, width: 0.20, height: 0.012, confidence: 0.97),
            BillOCRObservation(text: "-38.50", minX: 0.80, minY: 0.496, width: 0.12, height: 0.012, confidence: 0.99),
            BillOCRObservation(text: "-38.50", minX: 0.802, minY: 0.497, width: 0.12, height: 0.012, confidence: 0.99),
        ]

        let formatted = BillOCRLayoutFormatter.formatLines(obs)
        XCTAssertEqual(formatted, "美团外卖 | -38.50")
    }

    func testInfersSourceHint() {
        XCTAssertEqual(BillOCRLayoutFormatter.inferSourceHint(from: "微信支付账单 零钱"), .wechat)
        XCTAssertEqual(BillOCRLayoutFormatter.inferSourceHint(from: "微 信 | 支 付 凭 证\n支付方式 | 储蓄卡"), .wechat)
        XCTAssertEqual(BillOCRLayoutFormatter.inferSourceHint(from: "支付凭证\n收款方 | 示例商店\n支付方式 | 储蓄卡"), .wechat)
        XCTAssertEqual(BillOCRLayoutFormatter.inferSourceHint(from: "支付宝付款凭证\n收款方 | 示例商店\n支付方式 | 储蓄卡"), .alipay)
        XCTAssertEqual(BillOCRLayoutFormatter.inferSourceHint(from: "支付宝 花呗消费"), .alipay)
        XCTAssertEqual(BillOCRLayoutFormatter.inferSourceHint(from: "招商银行信用卡 消费"), .bank)
        XCTAssertEqual(BillOCRLayoutFormatter.inferSourceHint(from: "便利店 -12.00"), .auto)
        XCTAssertEqual(BillOCRLayoutFormatter.formatLines([]), "")
    }

    func testKeepsDistinctAdjacentLinesOnTallLongScreenshot() {
        // Simulates a 16,000 px tall screenshot where a 40 px line has normalized height 0.0025
        // and consecutive lines 55 px apart have deltaCenterY = 0.0034 (< old 0.004 floor).
        let obs: [BillOCRObservation] = [
            BillOCRObservation(text: "瑞幸咖啡", minX: 0.10, minY: 0.1000, width: 0.25, height: 0.0025, confidence: 0.99),
            BillOCRObservation(text: "-19.90", minX: 0.80, minY: 0.1002, width: 0.12, height: 0.0025, confidence: 0.99),
            BillOCRObservation(text: "瑞幸咖啡", minX: 0.10, minY: 0.1034, width: 0.25, height: 0.0025, confidence: 0.99),
            BillOCRObservation(text: "-19.90", minX: 0.80, minY: 0.1035, width: 0.12, height: 0.0025, confidence: 0.99),
        ]

        let formatted = BillOCRLayoutFormatter.formatLines(obs)
        XCTAssertEqual(formatted, "瑞幸咖啡 | -19.90\n瑞幸咖啡 | -19.90")
    }
}
