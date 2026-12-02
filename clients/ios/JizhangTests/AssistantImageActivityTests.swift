import Foundation
import XCTest
@testable import Jizhang

final class AssistantImageActivityTests: XCTestCase {
    func testPhaseTitlesAndTerminalClassificationAreFixedAndGeneric() {
        let phases = AssistantImagePhase.allCases
        XCTAssertEqual(phases.map(\.title), ["准备中", "正在上传", "正在识别", "待核对", "处理失败", "已取消"])
        XCTAssertEqual(phases.map(\.isTerminal), [false, false, false, true, true, true])
        XCTAssertTrue(phases.allSatisfy { !$0.symbol.isEmpty })
    }

    func testPercentIsClampedOnlyForUploading() {
        XCTAssertEqual(AssistantImageActivityAttributes.ContentState(phase: .uploading, percent: -8).percent, 0)
        XCTAssertEqual(AssistantImageActivityAttributes.ContentState(phase: .uploading, percent: 48).percent, 48)
        XCTAssertEqual(AssistantImageActivityAttributes.ContentState(phase: .uploading, percent: 180).percent, 100)
        XCTAssertNil(AssistantImageActivityAttributes.ContentState(phase: .uploading).percent)

        for phase in AssistantImagePhase.allCases where phase != .uploading {
            XCTAssertNil(AssistantImageActivityAttributes.ContentState(phase: phase, percent: 72).percent)
        }
    }

    func testCodableContractContainsOnlyOpaqueSubmissionAndSafeState() throws {
        let attributes = AssistantImageActivityAttributes(submissionID: UUID())
        let state = AssistantImageActivityAttributes.ContentState(phase: .uploading, percent: 37)
        let encoder = JSONEncoder()
        let attributesJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(attributes)) as? [String: Any])
        let stateJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(state)) as? [String: Any])

        XCTAssertEqual(Set(attributesJSON.keys), ["submissionID"])
        XCTAssertEqual(Set(stateJSON.keys), ["phase", "percent"])
        XCTAssertEqual(stateJSON["phase"] as? String, AssistantImagePhase.uploading.rawValue)
        XCTAssertEqual(stateJSON["percent"] as? Int, 37)

        let encoded = String(data: try encoder.encode(attributes), encoding: .utf8)! +
            String(data: try encoder.encode(state), encoding: .utf8)!
        for forbidden in ["owner", "conversation", "amount", "filename", "cookie", "clientRequestId", "requestID"] {
            XCTAssertFalse(encoded.localizedCaseInsensitiveContains(forbidden), "Unexpected field: \(forbidden)")
        }
    }
}
