import XCTest
@testable import Jizhang

@MainActor
final class BillImageImportStoreTests: XCTestCase {
    private final class MockOCR: BillVisionOCRProtocol {
        var callCount = 0
        var summary: BillOCRExtractionSummary

        init(summary: BillOCRExtractionSummary) {
            self.summary = summary
        }

        func extract(images: [Data], onProgress: @MainActor @escaping (Int, Int) -> Void) async throws -> BillOCRExtractionSummary {
            callCount += 1
            await onProgress(images.count, images.count)
            return summary
        }
    }

    private final class MockParser: BillOCRParser {
        var callCount = 0
        var handler: ([BillOCRImagePayload], String) async throws -> BillOCRParseResponse

        init(handler: @escaping ([BillOCRImagePayload], String) async throws -> BillOCRParseResponse) {
            self.handler = handler
        }

        func parse(images: [BillOCRImagePayload], timeZone: String) async throws -> BillOCRParseResponse {
            callCount += 1
            return try await handler(images, timeZone)
        }
    }

    private final class MockCommitter: BillBatchCommitClient {
        var recordedOperationIds: [String] = []
        var handler: (String, [BillBatchCreateItem]) async throws -> BillBatchCommitResponse

        init(handler: @escaping (String, [BillBatchCreateItem]) async throws -> BillBatchCommitResponse) {
            self.handler = handler
        }

        func commit(operationId: String, items: [BillBatchCreateItem]) async throws -> BillBatchCommitResponse {
            recordedOperationIds.append(operationId)
            return try await handler(operationId, items)
        }
    }

    private static var metadata: LedgerMetadata {
        LedgerMetadata(categories: [
            LedgerCategory(id: "parent", name: "饮食", type: 0, parentId: nil, icon: "", color: 0, isBuiltin: false),
            LedgerCategory(id: "cat-1", name: "午餐", type: 0, parentId: "parent", icon: "", color: 0, isBuiltin: false),
            LedgerCategory(id: "cat-2", name: "交通", type: 0, parentId: nil, icon: "", color: 0, isBuiltin: true),
            LedgerCategory(id: "income", name: "稿费", type: 1, parentId: nil, icon: "", color: 0, isBuiltin: false),
        ], accounts: [])
    }

    func testCategorySuggestionsRequireReviewAndOnlyLiveSameDirectionLeavesCanBeCommitted() async throws {
        let ocr = MockOCR(summary: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "午餐", sourceHint: .auto)], skippedImageIndices: []))
        let parser = MockParser { _, _ in
            let items = ["cat-1", "parent", "income", "removed"].enumerated().map { i, category in
                BillOCRCandidateDTO(candidateId: "row-\(i)", imageIndex: 0, type: 0, amountCents: 1250,
                    date: 1_766_160_000_123, categoryId: category, accountId: "cash", note: "午餐", tags: [],
                    isRefundCandidate: false, missing: [], duplicateInBatch: nil, ledgerDuplicates: [],
                    defaultSelected: true, categorySuggested: i == 0)
            }
            return BillOCRParseResponse(items: items, imageResults: [
                BillOCRImageResultDTO(imageIndex: 0, status: "ok", extractedCount: items.count, errorCode: nil, errorMessage: nil)
            ], totalExtracted: items.count)
        }
        let committer = MockCommitter { op, items in
            XCTAssertEqual(items.map(\.categoryId), ["cat-1", "cat-2"])
            XCTAssertEqual(items.map(\.date), [1_766_160_000_123, 1_766_160_000_123])
            return BillBatchCommitResponse(operationId: op, count: items.count)
        }
        let store = BillImageImportStore(ocrEngine: ocr, parser: parser, committer: committer,
            loadMetadata: { Self.metadata }, notifyLedgerChanged: {})
        store.setImages([Data([1])])
        await store.startRecognition()
        XCTAssertEqual(store.metadata.categoryName("cat-1"), "饮食 / 午餐")
        XCTAssertEqual(store.candidates.map(\.categoryId), ["cat-1", nil, nil, nil])
        store.toggleBulkSelection()
        XCTAssertTrue(store.selectedCandidates.isEmpty)
        store.chooseCategory("income", for: "row-1")
        store.chooseCategory("parent", for: "row-1")
        XCTAssertNil(store.candidates[1].categoryId)
        store.toggleSelection(id: "row-0")
        store.chooseCategory("cat-2", for: "row-1")
        XCTAssertEqual(store.selectedCandidates.count, 2)
        await store.commitSelected()
        XCTAssertEqual(store.stage, .committed(count: 2))
    }

    func testRetryParseReusesCachedOCRWithoutRerunningVision() async {
        let ocr = MockOCR(summary: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "瑞幸咖啡 -19.90", sourceHint: .wechat)],
            skippedImageIndices: []
        ))
        var shouldFail = true
        let parser = MockParser { _, _ in
            if shouldFail {
                throw APIError(status: 504, code: "AI_PROVIDER_TIMEOUT", message: "AI 服务响应超时，请稍后重试。")
            }
            return BillOCRParseResponse(
                items: [
                    BillOCRCandidateDTO(
                        candidateId: "img0-0", imageIndex: 0, type: 0, amountCents: 1990,
                        date: 1_766_160_000_000, categoryId: "cat-1", accountId: "acc-1",
                        note: "瑞幸咖啡", tags: [], isRefundCandidate: false, missing: [],
                        duplicateInBatch: nil, ledgerDuplicates: [], defaultSelected: true
                    )
                ],
                imageResults: [BillOCRImageResultDTO(imageIndex: 0, status: "ok", extractedCount: 1, errorCode: nil, errorMessage: nil)],
                totalExtracted: 1
            )
        }
        let committer = MockCommitter { op, items in BillBatchCommitResponse(operationId: op, count: items.count) }
        let store = BillImageImportStore(
            ocrEngine: ocr, parser: parser, committer: committer,
            loadMetadata: { Self.metadata }, notifyLedgerChanged: {}
        )

        store.setImages([Data([1, 2, 3])])
        await store.startRecognition()
        XCTAssertEqual(ocr.callCount, 1)
        XCTAssertEqual(store.stage, .idle)
        XCTAssertEqual(store.cachedPayloads.count, 1)

        shouldFail = false
        await store.retryParseUsingCachedOCR()
        XCTAssertEqual(ocr.callCount, 1)
        XCTAssertEqual(parser.callCount, 2)
        XCTAssertEqual(store.stage, .review)
        XCTAssertEqual(store.candidates.count, 1)
    }

    func testTimeoutFreezesOperationIdForSafeReplayWhile4xxUnfreezesForEdit() async {
        let ocr = MockOCR(summary: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "午餐 -25.00", sourceHint: .alipay)],
            skippedImageIndices: []
        ))
        let parser = MockParser { _, _ in
            BillOCRParseResponse(
                items: [
                    BillOCRCandidateDTO(
                        candidateId: "img0-0", imageIndex: 0, type: 0, amountCents: 2500,
                        date: 1_766_160_000_000, categoryId: "cat-1", accountId: "acc-1",
                        note: "午餐", tags: [], isRefundCandidate: false, missing: [],
                        duplicateInBatch: nil, ledgerDuplicates: [], defaultSelected: true
                    )
                ],
                imageResults: [BillOCRImageResultDTO(imageIndex: 0, status: "ok", extractedCount: 1, errorCode: nil, errorMessage: nil)],
                totalExtracted: 1
            )
        }
        var attempt = 0
        var ledgerBumps = 0
        let committer = MockCommitter { op, items in
            attempt += 1
            if attempt == 1 {
                throw APIError(status: 0, code: "TIMEOUT", message: "连接超时")
            }
            if attempt == 2 {
                throw APIError(status: 400, code: "VALIDATION", message: "第 1 条账单无效：分类已停用")
            }
            return BillBatchCommitResponse(operationId: op, count: items.count)
        }
        let store = BillImageImportStore(
            ocrEngine: ocr, parser: parser, committer: committer,
            loadMetadata: { Self.metadata }, notifyLedgerChanged: { ledgerBumps += 1 }
        )

        store.setImages([Data([1])])
        await store.startRecognition()
        XCTAssertEqual(store.stage, .review)

        await store.commitSelected()
        XCTAssertTrue(store.isCommitFrozen)
        let firstOpId = store.frozenCommitOperationId
        XCTAssertNotNil(firstOpId)

        await store.commitSelected()
        XCTAssertEqual(committer.recordedOperationIds, [firstOpId!, firstOpId!])
        XCTAssertFalse(store.isCommitFrozen)

        await store.commitSelected()
        XCTAssertEqual(committer.recordedOperationIds.count, 3)
        XCTAssertNotEqual(committer.recordedOperationIds[2], firstOpId)
        XCTAssertEqual(store.stage, .committed(count: 1))
        XCTAssertEqual(ledgerBumps, 1)
    }

    func testIncompleteCandidateCannotBeSelectedUntilCompleted() async {
        let ocr = MockOCR(summary: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "美团外卖 -38.50", sourceHint: .auto)],
            skippedImageIndices: []
        ))
        let parser = MockParser { _, _ in
            BillOCRParseResponse(
                items: [
                    BillOCRCandidateDTO(
                        candidateId: "img0-0", imageIndex: 0, type: 0, amountCents: 3850,
                        date: 1_766_160_000_000, categoryId: "cat-1", accountId: nil,
                        note: "美团外卖", tags: [], isRefundCandidate: false, missing: ["account"],
                        duplicateInBatch: nil, ledgerDuplicates: [], defaultSelected: false
                    )
                ],
                imageResults: [BillOCRImageResultDTO(imageIndex: 0, status: "ok", extractedCount: 1, errorCode: nil, errorMessage: nil)],
                totalExtracted: 1
            )
        }
        let committer = MockCommitter { op, items in BillBatchCommitResponse(operationId: op, count: items.count) }
        let store = BillImageImportStore(
            ocrEngine: ocr, parser: parser, committer: committer,
            loadMetadata: { Self.metadata }, notifyLedgerChanged: {}
        )

        store.setImages([Data([1])])
        await store.startRecognition()
        XCTAssertFalse(store.candidates[0].isComplete)
        store.toggleSelection(id: "img0-0")
        XCTAssertFalse(store.candidates[0].selected)

        var edited = store.candidates[0]
        edited.accountId = "acc-wechat"
        edited.selected = true
        store.updateCandidate(edited)
        XCTAssertTrue(store.candidates[0].isComplete)
        XCTAssertTrue(store.candidates[0].selected)
    }

    func testInvalidatedSessionDiscardsLateResponse() async {
        var sessionValid = true
        let ocr = MockOCR(summary: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "消费 -10.00", sourceHint: .auto)],
            skippedImageIndices: []
        ))
        let parser = MockParser { _, _ in
            sessionValid = false
            return BillOCRParseResponse(items: [], imageResults: [], totalExtracted: 0)
        }
        let committer = MockCommitter { op, items in BillBatchCommitResponse(operationId: op, count: items.count) }
        let store = BillImageImportStore(
            ocrEngine: ocr, parser: parser, committer: committer,
            loadMetadata: { Self.metadata }, notifyLedgerChanged: {},
            isSessionCurrent: { sessionValid }
        )

        store.setImages([Data([1])])
        await store.startRecognition()
        XCTAssertNotEqual(store.stage, .review)
    }

    func testDoubleTapCommitWhileSubmittingDoesNotCancelOrDuplicateCommit() async {
        let ocr = MockOCR(summary: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "午餐 -20.00", sourceHint: .wechat)],
            skippedImageIndices: []
        ))
        let parser = MockParser { _, _ in
            BillOCRParseResponse(
                items: [
                    BillOCRCandidateDTO(
                        candidateId: "img0-0", imageIndex: 0, type: 0, amountCents: 2000,
                        date: 1_766_160_000_000, categoryId: "cat-1", accountId: "acc-1",
                        note: "午餐", tags: [], isRefundCandidate: false, missing: [],
                        duplicateInBatch: nil, ledgerDuplicates: [], defaultSelected: true
                    )
                ],
                imageResults: [BillOCRImageResultDTO(imageIndex: 0, status: "ok", extractedCount: 1, errorCode: nil, errorMessage: nil)],
                totalExtracted: 1
            )
        }
        var resumeCommit: CheckedContinuation<BillBatchCommitResponse, Error>?
        let committer = MockCommitter { op, items in
            try await withCheckedThrowingContinuation { continuation in
                resumeCommit = continuation
                _ = (op, items)
            }
        }
        let store = BillImageImportStore(
            ocrEngine: ocr, parser: parser, committer: committer,
            loadMetadata: { Self.metadata }, notifyLedgerChanged: {}
        )

        store.setImages([Data([1])])
        await store.startRecognition()

        let first = Task { await store.commitSelected() }
        await Task.yield()
        XCTAssertEqual(store.stage, .submitting)
        XCTAssertEqual(committer.recordedOperationIds.count, 1)

        // Rapid re-entry while submitting must be ignored.
        store.launchCommit()
        await store.commitSelected()
        XCTAssertEqual(committer.recordedOperationIds.count, 1)

        resumeCommit?.resume(returning: BillBatchCommitResponse(operationId: committer.recordedOperationIds[0], count: 1))
        await first.value
        XCTAssertEqual(store.stage, .committed(count: 1))
    }

    func testCommitPreservesExactTransactionTimestampWithoutTruncatingToMidnight() async {
        // 2026-12-20 14:35:18 Asia/Shanghai = 1797748518000
        let exactTimestampMs: Int64 = 1_797_748_518_000
        let ocr = MockOCR(summary: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "瑞幸咖啡 12-20 14:35:18 | -19.90", sourceHint: .wechat)],
            skippedImageIndices: []
        ))
        let parser = MockParser { _, _ in
            BillOCRParseResponse(
                items: [
                    BillOCRCandidateDTO(
                        candidateId: "img0-0", imageIndex: 0, type: 0, amountCents: 1990,
                        date: exactTimestampMs, categoryId: "cat-1", accountId: "acc-1",
                        note: "瑞幸咖啡", tags: [], isRefundCandidate: false, missing: [],
                        duplicateInBatch: nil, ledgerDuplicates: [], defaultSelected: true
                    )
                ],
                imageResults: [BillOCRImageResultDTO(imageIndex: 0, status: "ok", extractedCount: 1, errorCode: nil, errorMessage: nil)],
                totalExtracted: 1
            )
        }
        var committedDates: [Int64] = []
        let committer = MockCommitter { op, items in
            committedDates = items.map(\.date)
            return BillBatchCommitResponse(operationId: op, count: items.count)
        }
        let store = BillImageImportStore(
            ocrEngine: ocr, parser: parser, committer: committer,
            loadMetadata: { Self.metadata }, notifyLedgerChanged: {}
        )

        store.setImages([Data([1])])
        await store.startRecognition()
        XCTAssertEqual(store.candidates.first?.date, exactTimestampMs)

        await store.commitSelected()
        XCTAssertEqual(committedDates, [exactTimestampMs])
    }
}
