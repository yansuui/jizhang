import XCTest
import UIKit
@testable import Jizhang

final class AssistantProtocolTests: XCTestCase {
    private func decode<T: Decodable>(_ value: Any, as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }

    private func message(id: String = "reply", text: String = "最终回复", cardStatus: String? = nil) -> [String: Any] {
        var content: [String: Any] = ["version": 1, "text": text, "generationId": "g1"]
        if let cardStatus { content["card"] = ["status": cardStatus, "summary": "示例草案"] }
        return ["id": id, "conversationId": "c1", "role": "assistant", "kind": "text", "content": content, "createdAt": 1_000]
    }

    private func snapshot(seq: Int = 0, status: String = "running", messages: [[String: Any]] = []) throws -> AssistantGenerationSnapshot {
        try decode([
            "version": 1, "id": "g1", "conversationId": "c1", "userMessageId": "u1", "userMessage": NSNull(),
            "status": status, "delivery": "stream", "lastSeq": seq, "createdAt": 1_000, "updatedAt": 1_001,
            "partialMessages": [], "messageIds": messages.compactMap { $0["id"] as? String }, "messages": messages,
            "outcome": status == "completed" ? "answer" as Any : NSNull() as Any, "error": NSNull()
        ])
    }

    private func event(_ seq: Int, type: String, fields: [String: Any] = [:]) throws -> AssistantStreamEvent {
        var json: [String: Any] = ["version": 1, "generationId": "g1", "seq": seq, "type": type]
        fields.forEach { json[$0] = $1 }
        return try decode(json)
    }

    func testEmojiDeltaUsesUTF16Offsets() throws {
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        try state.apply(event(1, type: "text-delta", fields: ["messageId": "reply", "step": 0, "offset": 0, "text": "🍵"]))
        try state.apply(event(2, type: "text-delta", fields: ["messageId": "reply", "step": 0, "offset": 2, "text": "喝茶"]))
        XCTAssertEqual(state.partials.first?.text, "🍵喝茶")
        XCTAssertEqual(state.lastSeq, 2)
    }

    func testWrongOffsetDoesNotAdvanceOrDuplicateText() throws {
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        try state.apply(event(1, type: "text-delta", fields: ["messageId": "reply", "step": 0, "offset": 0, "text": "🍵"]))
        XCTAssertThrowsError(try state.apply(event(2, type: "text-delta", fields: ["messageId": "reply", "step": 0, "offset": 1, "text": "wrong"]))) {
            XCTAssertEqual($0 as? AssistantProtocolError, .textOffset)
        }
        XCTAssertEqual(state.lastSeq, 1)
        XCTAssertEqual(state.partials.first?.text, "🍵")
    }

    func testFinalMessageTakesOverProvisionalID() throws {
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        try state.apply(event(1, type: "text-delta", fields: ["messageId": "reply", "step": 0, "offset": 0, "text": "部分"] ))
        try state.apply(event(2, type: "message", fields: ["message": message()]))
        let visible = state.merged(with: [])
        XCTAssertTrue(state.partials.isEmpty)
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible.first?.id, "reply")
        XCTAssertEqual(visible.first?.content.text, "最终回复")
    }

    func testHistoryConfirmedCardOverridesOldGenerationPendingCard() throws {
        let state = try AssistantGenerationState(snapshot(seq: 4, status: "completed", messages: [message(cardStatus: "pending")]), conversation: "c1")
        let history: AssistantMessage = try decode(message(cardStatus: "confirmed"))
        let visible = state.merged(with: [history])
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible[0].content.card?["status"].stringValue, "confirmed")
    }

    func testDuplicateReplayIsIgnoredButGapRequiresReconciliation() throws {
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        let first = try event(1, type: "state", fields: ["status": "running"])
        XCTAssertTrue(try state.apply(first))
        XCTAssertFalse(try state.apply(first))
        XCTAssertThrowsError(try state.apply(event(3, type: "state", fields: ["status": "running"]))) {
            XCTAssertEqual($0 as? AssistantProtocolError, .sequenceGap)
        }
        XCTAssertEqual(state.lastSeq, 1)
    }

    func testWrongConversationAndGenerationAreRejected() throws {
        XCTAssertThrowsError(try AssistantGenerationState(snapshot(), conversation: "other"))
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        let other: AssistantStreamEvent = try decode(["version": 1, "generationId": "other", "seq": 1, "type": "state", "status": "running"])
        XCTAssertThrowsError(try state.apply(other))
        XCTAssertEqual(state.lastSeq, 0)
    }

    func testOldSnapshotCannotReplaceNewText() throws {
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        try state.apply(event(1, type: "text-delta", fields: ["messageId": "reply", "step": 0, "offset": 0, "text": "新内容"]))
        XCTAssertFalse(try state.reconcile(snapshot(seq: 0)))
        XCTAssertEqual(state.partials.first?.text, "新内容")
    }

    func testTerminalCannotRegressToRunningAtSameCursor() throws {
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        try state.apply(event(1, type: "terminal", fields: ["status": "cancelled", "outcome": NSNull(), "messageIds": [], "error": NSNull()]))
        XCTAssertFalse(try state.reconcile(snapshot(seq: 1)))
        XCTAssertEqual(state.status, .cancelled)
    }

    func testFinalMessageCannotBelongToAnotherConversation() throws {
        var state = try AssistantGenerationState(snapshot(), conversation: "c1")
        var other = message(); other["conversationId"] = "c2"
        XCTAssertThrowsError(try state.apply(event(1, type: "message", fields: ["message": other])))
        XCTAssertTrue(state.messages.isEmpty)
    }

    func testSSEFramesAcceptLFCRLFAndCRIncludingSplitEmojiBytes() throws {
        for newline in ["\n", "\r\n", "\r"] {
            var parser = AssistantSSEParser()
            let content = "id: 1\(newline)event: text-delta\(newline)data: {\"version\":1,\"generationId\":\"g1\",\"seq\":1,\"type\":\"text-delta\",\"messageId\":\"reply\",\"step\":0,\"offset\":0,\"text\":\"🍵茶\"}\(newline)\(newline)"
            var frames: [AssistantSSEFrame] = []
            for byte in content.utf8 { if let frame = try parser.feed(byte) { frames.append(frame) } }
            XCTAssertEqual(frames.count, 1)
            XCTAssertEqual(try frames[0].decode().text, "🍵茶")
        }
    }

    func testSSECommentDoesNotBecomeEventAndIncompleteFrameIsNotAccepted() throws {
        var parser = AssistantSSEParser()
        var count = 0
        for byte in ": keep-alive\n\ndata: {\"type\":\"terminal\"}\n".utf8 {
            if try parser.feed(byte) != nil { count += 1 }
        }
        XCTAssertEqual(count, 0)
    }

    func testSSETransportIDMustMatchEnvelopeSequence() throws {
        let json = "{\"version\":1,\"generationId\":\"g1\",\"seq\":3,\"type\":\"state\",\"status\":\"running\"}"
        let frame = AssistantSSEFrame(id: "2", event: "state", data: Data(json.utf8))
        XCTAssertThrowsError(try frame.decode())
    }

    func testSSERejectsMalformedUTF8AndUnboundedLine() throws {
        var malformed = AssistantSSEParser()
        _ = try malformed.feed(0xFF)
        XCTAssertThrowsError(try malformed.feed(10))
        var oversized = AssistantSSEParser()
        for _ in 0..<(64 * 1_024) { _ = try oversized.feed(65) }
        XCTAssertThrowsError(try oversized.feed(65))
    }

    func testEmptyCompleteProgressIsNotDisplayed() throws {
        let item: AssistantMessage = try decode([
            "id": "p", "conversationId": "c1", "role": "assistant", "kind": "progress", "createdAt": 1_000,
            "content": ["version": 1, "progress": ["state": "complete"]]
        ])
        XCTAssertFalse(item.isVisible)
    }

    func testClarificationRejectsDuplicateOptionIDs() {
        let question = AssistantClarification(id: "q", selection: "single", question: "选哪个？",
            options: [.init(id: "a", label: "甲"), .init(id: "a", label: "乙")], allowFreeText: true)
        XCTAssertFalse(question.isValid)
    }

    @MainActor
    func testImagePreparationNormalizesToBoundedJPEGAndSafeExtension() throws {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            UIColor.red.setFill(); context.cgContext.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        let image = try AssistantImageFile.prepare(data: XCTUnwrap(source.pngData()), name: "folder/receipt.heic")
        XCTAssertEqual(image.name, "folder-receipt.jpg")
        XCTAssertEqual(image.contentType, "image/jpeg")
        XCTAssertEqual(Array(image.data.prefix(2)), [0xFF, 0xD8])
        XCTAssertLessThanOrEqual(image.data.count, 5 * 1_024 * 1_024)
        let decoded = try XCTUnwrap(UIImage(data: image.data))
        XCTAssertEqual(decoded.imageOrientation, .up)
    }

    func testImagePreparationRejectsUnreadableOrOversizedInput() {
        XCTAssertThrowsError(try AssistantImageFile.prepare(data: Data()))
        XCTAssertThrowsError(try AssistantImageFile.prepare(data: Data("not-an-image".utf8)))
        XCTAssertThrowsError(try AssistantImageFile.prepare(data: Data(repeating: 0, count: 20 * 1_024 * 1_024 + 1)))
    }

    func testImageSubmissionUsesExactMessageWireFields() throws {
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let image = AssistantImageFile(name: "receipt.jpg", data: bytes, contentType: "image/jpeg")
        let submission = AssistantImageSubmission(file: image, text: "请先给我核对草案")
        let body = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(submission.body))
        XCTAssertEqual(Set(body.objectValue?.keys.map { $0 } ?? []), ["clientRequestId", "text", "attachment"])
        XCTAssertEqual(body["clientRequestId"].stringValue, submission.requestID)
        XCTAssertFalse(submission.requestID.isEmpty)
        XCTAssertEqual(body["text"].stringValue, "请先给我核对草案")
        let attachment = body["attachment"]
        XCTAssertEqual(Set(attachment.objectValue?.keys.map { $0 } ?? []), ["kind", "fileName", "contentType", "fileBase64"])
        XCTAssertEqual(attachment["kind"].stringValue, "image")
        XCTAssertEqual(attachment["fileName"].stringValue, "receipt.jpg")
        XCTAssertEqual(attachment["contentType"].stringValue, "image/jpeg")
        XCTAssertEqual(attachment["fileBase64"].stringValue.flatMap { Data(base64Encoded: $0) }, bytes)
        XCTAssertEqual(submission.body, body, "Reading the body again must keep the request identity and bytes")
    }

    func testBillSubmissionKeepsLegacyAttachmentWireFields() {
        let file = AssistantBillFile(name: "bills.csv", data: Data("fixture".utf8))
        let body = AssistantFileSubmission(file: file, text: "预览账单").body
        XCTAssertEqual(Set(body["attachment"].objectValue?.keys.map { $0 } ?? []), ["source", "fileName", "fileBase64"])
        XCTAssertEqual(body["attachment"]["source"].stringValue, "auto")
        XCTAssertEqual(body["attachment"]["fileBase64"].stringValue, file.data.base64EncodedString())
    }

    func testPendingImageLocksComposerAndHasSpecificStatus() {
        var thread = AssistantThread()
        thread.pendingImageSubmission = AssistantImageSubmission(
            file: AssistantImageFile(name: "receipt.jpg", data: Data([1]), contentType: "image/jpeg"), text: "核对")
        XCTAssertTrue(thread.composerLocked)
        XCTAssertEqual(thread.statusLabel, "图片上传结果待核对")
        thread.sending = true
        XCTAssertEqual(thread.statusLabel, "正在上传图片")
        thread.pendingImageSubmission = nil
        XCTAssertEqual(thread.statusLabel, "正在发送")
    }

    func testImageAttachmentMetadataDoesNotExposePayload() throws {
        let value: JSONValue = .object(["kind": .string("image"), "fileName": .string("receipt.jpg"),
            "contentType": .string("image/jpeg"), "sizeBytes": .integer(2_048), "fileBase64": .string("private-payload")])
        let attachment = try XCTUnwrap(AssistantImageAttachment.from(value))
        XCTAssertEqual(attachment.fileName, "receipt.jpg")
        XCTAssertEqual(attachment.sizeBytes, 2_048)
        XCTAssertTrue(attachment.summary.contains("JPEG"))
        XCTAssertFalse(attachment.summary.contains("private-payload"))
        XCTAssertNil(AssistantImageAttachment.from(.object(["fileName": .string("bills.csv"), "source": .string("auto")])))
        let item = AssistantMessage(id: "image-card", conversationId: "a", role: "assistant", kind: "tool-card",
            content: AssistantMessageContent(card: .object(["attachment": value])), createdAt: 1)
        XCTAssertEqual(item.imageAttachment, attachment)
        XCTAssertTrue(item.isVisible)
    }

    func testDraftRevisionEncodesMissingTypeAndDateFromSchema() throws {
        let original: JSONValue = .object(["type": .null, "date": .null, "amountCents": .integer(2550)])
        let schema: JSONValue = .object(["properties": .object([
            "type": .object(["enum": .array([.string("expense"), .string("income")])]),
            "date": .object(["type": .array([.string("string"), .string("integer")])]),
            "amountCents": .object(["type": .integer(0)])
        ])])
        let arguments = try AssistantDraftEditing.arguments(original: original, schema: schema,
            edits: ["type": "expense", "date": "2026-11-29"])
        XCTAssertEqual(arguments["type"].stringValue, "expense")
        XCTAssertEqual(arguments["date"].stringValue, "2026-11-29")
        XCTAssertEqual(arguments["amountCents"].intValue, 2550)
    }

    func testPendingSubmissionKeepsExactRequestBodyForExplicitRetry() {
        let pending = AssistantSubmission(requestID: "same-id", input: .object(["type": .string("text"), "text": .string("看看预算")]), draftText: "看看预算")
        XCTAssertEqual(pending.body["clientRequestId"].stringValue, "same-id")
        XCTAssertEqual(pending.body["input"]["text"].stringValue, "看看预算")
        XCTAssertEqual(pending.body["clientCapabilities"].arrayValue, [.string("workspace-v1")])
        XCTAssertEqual(pending.body.objectValue?.count, 4)
    }
}
