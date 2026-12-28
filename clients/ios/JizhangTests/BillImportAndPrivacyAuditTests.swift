import SwiftUI
import UIKit
import XCTest
@testable import Jizhang

/// Behavior regressions for audit track B. These exercise presentation values and the real
/// import state machine; OCR, AI parsing and committing are replaced only at their I/O boundaries.
@MainActor
final class BillImportAndPrivacyAuditTests: XCTestCase {
    func testHiddenBalancesUseTheSameMaskAndEqualRatiosForEveryMagnitude() {
        let fixtures: [(Int64, Int64)] = [(0, 0), (1, 9_999_999_999), (900, 100), (.max, .max)]
        for (assets, liabilities) in fixtures {
            let ratios = HomePrivacyPresentation.assetRatios(assets: assets, liabilities: liabilities, hidden: true)
            XCTAssertEqual(ratios.assets, 0.5)
            XCTAssertEqual(ratios.liabilities, 0.5)
            XCTAssertEqual(HomePrivacyPresentation.money(assets, hidden: true), "••••")
            XCTAssertEqual(HomePrivacyPresentation.money(-liabilities, hidden: true), "••••")
            XCTAssertEqual(HomePrivacyPresentation.chartValue(assets, hidden: true), 1)
            XCTAssertEqual(HomePrivacyPresentation.chartValue(liabilities, hidden: true), 1)
        }
    }

    func testVisibleBalancesKeepIntegerFormattingAndDoNotOverflowRatioCalculation() {
        XCTAssertEqual(HomePrivacyPresentation.money(.max, hidden: false), "¥92,233,720,368,547,758.07")
        let equal = HomePrivacyPresentation.assetRatios(assets: .max, liabilities: .max, hidden: false)
        XCTAssertEqual(equal.assets, 0.5)
        XCTAssertEqual(equal.liabilities, 0.5)
        let skewed = HomePrivacyPresentation.assetRatios(assets: 900, liabilities: 100, hidden: false)
        XCTAssertEqual(skewed.assets, 0.9, accuracy: 0.000_001)
        XCTAssertEqual(skewed.liabilities, 0.1, accuracy: 0.000_001)
        let empty = HomePrivacyPresentation.assetRatios(assets: -100, liabilities: 0, hidden: false)
        XCTAssertEqual(empty.assets, 0)
        XCTAssertEqual(empty.liabilities, 0)
    }

    func testHomeQuickActionsStayBalancedWhenStandaloneLargeTextPreviewHasThreeEntries() {
        XCTAssertEqual(HomeView.quickActionColumnCount(actionCount: 3, dynamicTypeSize: .accessibility1), 3)
        XCTAssertEqual(HomeView.quickActionColumnCount(actionCount: 4, dynamicTypeSize: .accessibility1), 2)
        XCTAssertEqual(HomeView.quickActionColumnCount(actionCount: 4, dynamicTypeSize: .large), 4)
        XCTAssertEqual(HomeView.quickActionColumnCount(actionCount: 0, dynamicTypeSize: .large), 1)
    }

    func testThreeDetailActionsWrapAt375PointWidthBeforeShrinkingTheirLabels() {
        // 375pt screen - 36pt overlay margins - 36pt card content padding = 303pt.
        XCTAssertEqual(LedgerBillActionLayout.rowIndices(idealWidths: [64, 174, 66], availableWidth: 303),
                       [[0, 1], [2]])
        XCTAssertEqual(LedgerBillActionLayout.rowIndices(idealWidths: [54, 122, 54], availableWidth: 303),
                       [[0, 1, 2]])
        XCTAssertEqual(LedgerBillActionLayout.rowIndices(idealWidths: [54, 122, 54], availableWidth: 220),
                       [[0, 1], [2]])
    }

    func testAccessibilityActionsKeepTheirOrderAndEachGetAFullWidthRow() {
        XCTAssertEqual(LedgerBillActionLayout.rowIndices(idealWidths: [96, 260, 96], availableWidth: 303,
                                                       forceVertical: true), [[0], [1], [2]])
        XCTAssertEqual(LedgerBillActionLayout.rowIndices(idealWidths: [], availableWidth: 303), [])
    }

    func testLayoutMeasurementHandlesUnspecifiedAndNonFiniteProposalsWithoutLosingActions() {
        XCTAssertEqual(LedgerBillActionLayout.rowIndices(idealWidths: [54, 122, 54], availableWidth: .nan),
                       [[0], [1], [2]])
        XCTAssertEqual(LedgerBillActionLayout.rowIndices(idealWidths: [.infinity, 54], availableWidth: 303),
                       [[0, 1]])
    }

    func testNativeActionLayoutKeeps44PointTargetsWithinA375PointCard() async throws {
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility3] {
            let frames = try await actionFrames(at: size)
            let edit = try XCTUnwrap(frames["edit"])
            let allocate = try XCTUnwrap(frames["allocate"])
            let delete = try XCTUnwrap(frames["delete"])
            for frame in [edit, allocate, delete] {
                XCTAssertGreaterThanOrEqual(frame.width, 44)
                XCTAssertGreaterThanOrEqual(frame.height, 44)
                XCTAssertGreaterThanOrEqual(frame.minX, -0.5)
                XCTAssertLessThanOrEqual(frame.maxX, 303.5)
            }
            XCTAssertFalse(edit.intersects(allocate))
            XCTAssertFalse(allocate.intersects(delete))
            XCTAssertFalse(edit.intersects(delete))
            if size == .large {
                XCTAssertGreaterThan(allocate.width, edit.width, "A long title needs its natural width, not one microscopic equal column")
            }
            if size.isAccessibilitySize {
                XCTAssertEqual(edit.width, 303, accuracy: 0.5)
                XCTAssertEqual(allocate.width, 303, accuracy: 0.5)
                XCTAssertEqual(delete.width, 303, accuracy: 0.5)
                XCTAssertGreaterThan(allocate.minY, edit.maxY)
                XCTAssertGreaterThan(delete.minY, allocate.maxY)
            }
        }
    }

    func testNativeDailySummaryStacksLargeTotalsAt375PointWidth() {
        let summary = LedgerDaySummary(day: "2026-12-25", expenseCents: .max, incomeCents: .max, count: 2)
        let header = LedgerDaySummaryHeader(day: summary.day, summary: summary)
            .environment(\.dynamicTypeSize, .large)
        let narrow = measuredSize(header, width: 339) // 375pt minus the two 18pt scroll margins.
        let wide = measuredSize(header, width: 720)
        XCTAssertEqual(narrow.width, 339, accuracy: 0.5)
        XCTAssertGreaterThan(narrow.height, wide.height + 20,
                             "Long authoritative totals must get separate rows, not tiny equal columns")
    }

    func testNativeDailySummaryAmountWrapsAtMaximumDynamicTypeInsteadOfShrinkingToOneLine() {
        let metric = LedgerDaySummaryMetric(title: "支出", amount: LedgerFormat.money(.max),
            symbol: "arrow.up.right", tint: .primary, intrinsicWidth: false)
            .environment(\.dynamicTypeSize, .accessibility5)
        let wrapped = measuredSize(metric, width: 307) // The 375pt day card's inner width.
        let natural = measuredSize(metric, width: 1_200)
        XCTAssertEqual(wrapped.width, 307, accuracy: 0.5)
        XCTAssertGreaterThan(wrapped.height, natural.height + 20,
                             "The whole money value must wrap at a readable font size")
    }

    #if DEBUG
    func testNativeBillReviewAt375PointsAndCompactLandscape() async throws {
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"), credentialStore: CoreMemoryCredentialStore(),
                                restoreSession: false)
        defer { api.invalidate() }
        let parsed = response([dto(index: 0, amount: 9_007_199_254_740_991),
                               dto(index: 1, amount: 1990, date: 1_797_748_500_000, type: 1, refund: true)])
        let committer = AuditCommitter()
        let store = BillImageImportStore(ocrEngine: AuditOCR(), parser: AuditParser { _, _ in parsed }, committer: committer,
            loadMetadata: { Self.reviewMetadata }, notifyLedgerChanged: { XCTFail("A screenshot must never write to the ledger") })
        store.setImages([Data([1]), Data([2])])
        await store.startRecognition()
        XCTAssertEqual(store.stage, .review)
        try await captureJizhangPreview("bill-import-review-375-accessibility-dark", appearance: .dark, captureBottom: true) {
            BillImageImportView(api: api, previewStore: store)
                .environment(\.dynamicTypeSize, .accessibility2)
        }
        try await captureJizhangPreview("bill-import-review-landscape", size: CGSize(width: 667, height: 375), captureBottom: true) {
            BillImageImportView(api: api, previewStore: store)
        }
        XCTAssertEqual(store.selectedCandidates.map(\.id), ["candidate-0"])
        XCTAssertTrue(committer.requests.isEmpty)
    }
    #endif

    func testDateRangeIncludesTheEntireBeijingDayAcrossUTCMidnight() throws {
        let start = try utcDate("2026-12-24T16:10:00Z") // Beijing December 25, 00:10
        let end = try utcDate("2026-12-25T15:55:00Z")   // Beijing December 25, 23:55
        let bounds = try XCTUnwrap(LedgerBillDates.range(start: start, end: end))
        XCTAssertEqual(bounds.from, 1_798_128_000_000)
        XCTAssertEqual(bounds.to, 1_798_214_400_000)
        XCTAssertNil(LedgerBillDates.range(start: end.addingTimeInterval(86_400), end: start))
    }

    func testDetailDateKeepsTheClockForOlderYearsAndBeijingRelativeDays() throws {
        let now = try utcDate("2026-12-24T01:00:00Z")
        XCTAssertEqual(LedgerBillDates.detailDate(1_766_212_518_123, now: now), "2025年12月20日 14:35")
        let today = LedgerBillDates.milliseconds(try utcDate("2026-12-24T06:35:18Z"))
        let yesterday = LedgerBillDates.milliseconds(try utcDate("2026-12-23T06:35:18Z"))
        XCTAssertEqual(LedgerBillDates.detailDate(today, now: now), "今天 14:35")
        XCTAssertEqual(LedgerBillDates.detailDate(yesterday, now: now), "昨天 14:35")
        let newYear = try utcDate("2026-12-31T16:10:00Z") // Beijing January 1
        let lastYear = LedgerBillDates.milliseconds(try utcDate("2026-12-31T06:35:18Z"))
        XCTAssertEqual(LedgerBillDates.detailDate(lastYear, now: newYear), "昨天 14:35")
    }

    func testEditingOtherFieldsKeepsOriginalMillisecondsAndIntegerCents() throws {
        let original: Int64 = 1_797_748_518_123
        let unchangedDate = Date(timeIntervalSince1970: Double(original) / 1_000)
        var candidate = BillImportCandidate(dto: dto(amount: 9_007_199_254_740_991, date: original))
        candidate.note = "  补充备注  "
        candidate.date = LedgerBillDates.editedMilliseconds(unchangedDate, original: original)
        let item = try XCTUnwrap(candidate.toBatchItem())
        XCTAssertEqual(item.date, 1_797_748_518_123)
        XCTAssertEqual(item.amountCents, 9_007_199_254_740_991)
        XCTAssertEqual(item.note, "补充备注")
        XCTAssertEqual(LedgerBillDates.editedMilliseconds(unchangedDate.addingTimeInterval(60), original: original),
                       1_797_748_578_123)
    }

    func testMissingDuplicateAndRefundWarningsCoexistWithoutAutomaticSelection() {
        let duplicate = BillOCRLedgerDuplicate(id: "existing", date: 1_797_748_518_123, amountCents: 1990,
                                              accountName: "微信", categoryName: "餐饮", note: "咖啡")
        let candidate = BillImportCandidate(dto: dto(account: nil, refund: true,
            batchDuplicate: BillOCRBatchDuplicate(matchedCandidateId: "first", matchedImageIndex: 0),
            ledgerDuplicates: [duplicate], missing: ["account"], defaultSelected: false))
        XCTAssertEqual(candidate.warnings, [.missing(["账户"]), .ledgerDuplicate, .batchDuplicate(imageIndex: 0), .refund])
        XCTAssertFalse(candidate.selected)
    }

    func testDuplicateAndRefundCandidatesRequireExplicitSelectionEvenWhenComplete() async {
        let parser = AuditParser { _, _ in
            self.response([self.dto(refund: true,
                batchDuplicate: BillOCRBatchDuplicate(matchedCandidateId: "other", matchedImageIndex: 0),
                defaultSelected: true)])
        }
        let store = makeStore(parser: parser)
        store.setImages([Data([1])])
        await store.startRecognition()
        XCTAssertTrue(store.candidates[0].isComplete)
        XCTAssertFalse(store.candidates[0].selected, "A warning must never silently opt a record into a financial write")
        store.toggleSelection(id: "candidate-0")
        XCTAssertEqual(store.selectedCandidates.count, 1, "Review still permits an intentional duplicate override")
    }

    func testBulkSelectionLeavesWarningsForIndividualReviewAndKeepsManualChoices() async {
        let duplicate = BillOCRLedgerDuplicate(id: "existing", date: 1_797_748_518_123, amountCents: 1990,
                                              accountName: "微信", categoryName: "餐饮", note: "咖啡")
        let parser = AuditParser { _, _ in
            self.response([
                self.dto(index: 0, amount: 100, defaultSelected: false),
                self.dto(index: 1, ledgerDuplicates: [duplicate]),
                self.dto(index: 2, batchDuplicate: BillOCRBatchDuplicate(matchedCandidateId: "candidate-0", matchedImageIndex: 0)),
                self.dto(index: 3, type: 1, refund: true),
                self.dto(index: 4, account: nil, missing: ["account"])
            ])
        }
        let committer = AuditCommitter()
        let store = makeStore(parser: parser, committer: committer)
        store.setImages((1...5).map { Data([UInt8($0)]) })
        await store.startRecognition()
        XCTAssertEqual(store.stage, .review)
        store.toggleBulkSelection()
        XCTAssertEqual(store.selectedCandidates.map(\.id), ["candidate-0"])
        XCTAssertTrue(store.isBulkSelectionActive)
        store.toggleSelection(id: "candidate-1")
        store.toggleBulkSelection()
        XCTAssertEqual(store.selectedCandidates.map(\.id), ["candidate-1"])
        XCTAssertFalse(store.isBulkSelectionActive)
        store.toggleBulkSelection()
        await store.commitSelected()
        XCTAssertEqual(committer.requests.first?.items.map(\.amountCents), [100, 1990])
    }

    func testNoBulkActionCanSelectAnEntirelyFlaggedBatch() async {
        let store = makeStore(parser: AuditParser { _, _ in self.response([self.dto(refund: true)]) })
        store.setImages([Data([1])])
        await store.startRecognition()
        store.toggleBulkSelection()
        XCTAssertFalse(store.isBulkSelectionActive)
        XCTAssertTrue(store.selectedCandidates.isEmpty)
        store.toggleSelection(id: "candidate-0")
        XCTAssertEqual(store.selectedCandidates.count, 1)
    }

    func testCompletingAMissingFieldOnlyAutoSelectsUnflaggedRecords() async throws {
        let parser = AuditParser { _, _ in
            self.response([self.dto(index: 0, account: nil), self.dto(index: 1, account: nil, refund: true)])
        }
        let store = makeStore(parser: parser)
        store.setImages([Data([1]), Data([2])])
        await store.startRecognition()
        for var row in store.candidates {
            row.accountId = "cash"
            row.selected = row.isRefundCandidate
            XCTAssertTrue(store.updateCandidate(row))
        }
        XCTAssertEqual(store.selectedCandidates.map(\.id), ["candidate-0"])
        store.toggleSelection(id: "candidate-0")
        var row = try XCTUnwrap(store.candidates.first)
        row.note = "改备注后仍保持取消勾选"
        XCTAssertTrue(store.updateCandidate(row))
        XCTAssertTrue(store.selectedCandidates.isEmpty)
    }

    func testPhotoRemovalKeepsSourceIdentityWhileOCRIndicesBecomeContiguous() async {
        let store = makeStore()
        store.setSourceImages([
            BillImportSourceImage(id: "photo-a", data: Data([1])),
            BillImportSourceImage(id: "photo-b", data: Data([2])),
            BillImportSourceImage(id: "photo-c", data: Data([3]))
        ])
        store.removeImage(at: 1)
        XCTAssertEqual(store.sourceImages.map(\.id), ["photo-a", "photo-c"])
        XCTAssertEqual(store.imageDataList, [Data([1]), Data([3])])
        await store.startRecognition()
        XCTAssertEqual(store.candidates.map(\.imageIndex), [0, 1])
        XCTAssertEqual(store.candidates.map(\.sourceImageID), ["photo-a", "photo-c"])
        XCTAssertEqual(store.imageResults.map(\.imageIndex), [0, 1])
        store.returnToSelection()
        XCTAssertEqual(store.stage, .idle)
        XCTAssertEqual(store.sourceImages.map(\.id), ["photo-a", "photo-c"])
        XCTAssertTrue(store.candidates.isEmpty)
        XCTAssertTrue(store.cachedPayloads.isEmpty)
    }

    func testSourceSelectionDropsEmptyDuplicateAndExcessPhotosWithoutChangingAcceptedIdentities() {
        let store = makeStore()
        let photos = (0..<12).map { BillImportSourceImage(id: "photo-\($0)", data: Data([UInt8($0)])) }
        store.setSourceImages([BillImportSourceImage(id: "empty", data: Data()), photos[0], photos[0]] + Array(photos.dropFirst()))
        XCTAssertEqual(store.sourceImages.map(\.id),
                       ["photo-0", "photo-1", "photo-2", "photo-3", "photo-4", "photo-5", "photo-6", "photo-7", "photo-8", "photo-9"])
        XCTAssertEqual(store.imageDataList, (0..<10).map { Data([UInt8($0)]) })
    }

    func testReplacingPhotosInvalidatesLateOCRInsteadOfAttachingItToANewSource() async {
        let started = expectation(description: "Old photo OCR started")
        var resume: CheckedContinuation<BillOCRExtractionSummary, Error>?
        let ocr = AuditOCR { _ in
            started.fulfill()
            return try await withCheckedThrowingContinuation { resume = $0 }
        }
        let store = makeStore(ocr: ocr)
        store.setSourceImages([BillImportSourceImage(id: "old-photo", data: Data([1]))])
        let oldRecognition = Task { await store.startRecognition() }
        await fulfillment(of: [started], timeout: 3)
        store.setSourceImages([BillImportSourceImage(id: "new-photo", data: Data([2]))])
        resume?.resume(returning: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "old photo", sourceHint: .auto)], skippedImageIndices: []))
        await oldRecognition.value
        XCTAssertEqual(store.stage, .idle)
        XCTAssertEqual(store.sourceImages.map(\.id), ["new-photo"])
        XCTAssertTrue(store.candidates.isEmpty)
        XCTAssertTrue(store.cachedPayloads.isEmpty)
    }

    func testCancellingRecognitionReturnsToSelectionEvenWhenOCRIgnoresCancellation() async {
        let started = expectation(description: "OCR started")
        var resume: CheckedContinuation<BillOCRExtractionSummary, Error>?
        let ocr = AuditOCR { _ in
            started.fulfill()
            return try await withCheckedThrowingContinuation { resume = $0 }
        }
        let store = makeStore(ocr: ocr)
        store.setSourceImages([BillImportSourceImage(id: "photo-a", data: Data([1]))])
        let recognition = Task { await store.startRecognition() }
        await fulfillment(of: [started], timeout: 3)
        recognition.cancel()
        resume?.resume(returning: BillOCRExtractionSummary(
            payloads: [BillOCRImagePayload(index: 0, ocrText: "late result", sourceHint: .auto)], skippedImageIndices: []))
        await recognition.value
        XCTAssertEqual(store.stage, .idle)
        XCTAssertEqual(store.sourceImages.map(\.id), ["photo-a"])
        XCTAssertTrue(store.cachedPayloads.isEmpty)
        XCTAssertTrue(store.candidates.isEmpty)
    }

    func testCancellingCachedReparseLeavesOCRRetryableRatherThanStrandingTheSpinner() async {
        let parser = AuditParser { _, _ in throw URLError(.timedOut) }
        let store = makeStore(parser: parser)
        store.setImages([Data([1])])
        await store.startRecognition()
        let cached = store.cachedPayloads
        let started = expectation(description: "Cached reparse started")
        var resume: CheckedContinuation<BillOCRParseResponse, Error>?
        parser.handler = { _, _ in
            started.fulfill()
            return try await withCheckedThrowingContinuation { resume = $0 }
        }
        let reparse = Task { await store.retryParseUsingCachedOCR() }
        await fulfillment(of: [started], timeout: 3)
        reparse.cancel()
        resume?.resume(returning: response([dto()]))
        await reparse.value
        XCTAssertEqual(store.stage, .idle)
        XCTAssertEqual(store.cachedPayloads, cached)
        XCTAssertTrue(store.candidates.isEmpty)
        parser.handler = { images, _ in self.response(images.map { self.dto(index: $0.index) }) }
        await store.retryParseUsingCachedOCR()
        XCTAssertEqual(store.stage, .review)
        XCTAssertEqual(store.candidates.first?.sourceImageID, store.sourceImages.first?.id)
    }

    func testRemovingAPhotoAfterParseFailureAlsoClearsItsOCRAndSkippedIndices() async {
        let ocr = AuditOCR { _ in
            BillOCRExtractionSummary(payloads: [BillOCRImagePayload(index: 0, ocrText: "coffee", sourceHint: .wechat)],
                                     skippedImageIndices: [1])
        }
        let parser = AuditParser { _, _ in throw URLError(.timedOut) }
        let store = makeStore(ocr: ocr, parser: parser)
        store.setImages([Data([1]), Data([2])])
        await store.startRecognition()
        XCTAssertFalse(store.cachedPayloads.isEmpty)
        XCTAssertEqual(store.skippedImageIndices, [1])
        store.removeImage(at: 1)
        XCTAssertTrue(store.cachedPayloads.isEmpty)
        XCTAssertTrue(store.skippedImageIndices.isEmpty)
        XCTAssertTrue(store.imageResults.isEmpty)
        XCTAssertNil(store.errorMessage)
    }

    func testUnmatchedParserImageIndexCannotBecomeABookableCandidate() async {
        let parser = AuditParser { _, _ in self.response([self.dto(index: 1)]) }
        let store = makeStore(parser: parser)
        store.setSourceImages([BillImportSourceImage(id: "only-photo", data: Data([1]))])
        await store.startRecognition()
        XCTAssertEqual(store.stage, .idle)
        XCTAssertTrue(store.candidates.isEmpty)
        XCTAssertNotNil(store.errorMessage)
    }

    func testInvalidImageCountsAndFailedSourcesCannotBeSilentlyCommitted() async {
        let parser = AuditParser { _, _ in
            BillOCRParseResponse(items: [self.dto()], imageResults: [
                BillOCRImageResultDTO(imageIndex: 0, status: "failed", extractedCount: 1, errorCode: nil, errorMessage: nil)
            ], totalExtracted: 1)
        }
        let store = makeStore(parser: parser)
        store.setImages([Data([1])])
        await store.startRecognition()
        XCTAssertEqual(store.stage, .idle)
        XCTAssertTrue(store.candidates.isEmpty)
        XCTAssertNotNil(store.errorMessage)
        parser.handler = { _, _ in
            BillOCRParseResponse(items: [self.dto()], imageResults: self.response([self.dto()]).imageResults,
                                 totalExtracted: 2)
        }
        await store.retryParseUsingCachedOCR()
        XCTAssertEqual(store.stage, .idle)
        XCTAssertTrue(store.selectedCandidates.isEmpty)
        parser.handler = { _, _ in self.response([self.dto()]) }
        await store.retryParseUsingCachedOCR()
        XCTAssertEqual(store.stage, .review)
        XCTAssertEqual(store.selectedCandidates.count, 1)
    }

    func testUnsafeAmountCannotOverflowSelectionOrEnterBatch() async {
        let parser = AuditParser { _, _ in
            self.response([self.dto(amount: .max), self.dto(index: 1, amount: LedgerDaySummaryPage.maximumCents)])
        }
        let store = makeStore(parser: parser)
        store.setImages([Data([1]), Data([2])])
        await store.startRecognition()
        XCTAssertEqual(store.candidates.first?.missingLabels, ["金额"])
        XCTAssertNil(store.candidates.first?.toBatchItem())
        XCTAssertEqual(store.selectedCandidates.count, 1)
        guard store.selectedCandidates.count == 1 else { return }
        XCTAssertEqual(store.selectedExpenseCents, LedgerDaySummaryPage.maximumCents)
    }

    func testThrottledReplayStillUsesOriginalOperationAndItems() async throws {
        let committer = AuditCommitter { _, _ in throw URLError(.timedOut) }
        let store = makeStore(committer: committer)
        store.setImages([Data([1])])
        await store.startRecognition()
        await store.commitSelected()
        let originalID = try XCTUnwrap(store.frozenCommitOperationId)
        committer.handler = { _, _ in throw APIError(status: 429, code: "RATE_LIMITED", message: "请稍后重试。") }
        await store.commitSelected()
        XCTAssertEqual(store.frozenCommitOperationId, originalID)
        XCTAssertFalse(store.canEditCandidates)
        committer.handler = { op, items in BillBatchCommitResponse(operationId: op, count: items.count) }
        await store.commitSelected()
        XCTAssertEqual(store.stage, .committed(count: 1))
        XCTAssertEqual(committer.requests.map(\.operationId), Array(repeating: originalID, count: 3))
        XCTAssertEqual(committer.requests.first?.items, committer.requests.last?.items)
    }

    func testCandidateEditFromADifferentSourceCannotOverwriteTheCurrentPhoto() async {
        let store = makeStore()
        store.setSourceImages([BillImportSourceImage(id: "photo-a", data: Data([1]))])
        await store.startRecognition()
        var stale = BillImportCandidate(dto: dto(), sourceImageID: "removed-photo")
        stale.note = "stale sheet"
        XCTAssertFalse(store.updateCandidate(stale))
        XCTAssertEqual(store.candidates[0].note, "咖啡")
        XCTAssertEqual(store.candidates[0].sourceImageID, "photo-a")
    }

    func testLaunchingCommitFreezesSynchronouslyAndRapidReentryCannotCancelIt() async throws {
        let started = expectation(description: "Commit started")
        var resume: CheckedContinuation<BillBatchCommitResponse, Error>?
        let committer = AuditCommitter { _, _ in
            started.fulfill()
            return try await withCheckedThrowingContinuation { resume = $0 }
        }
        let store = makeStore(committer: committer)
        store.setSourceImages([BillImportSourceImage(id: "photo-a", data: Data([1]))])
        await store.startRecognition()
        store.launchCommit()
        XCTAssertEqual(store.stage, .submitting, "The confirmation tap must lock state before its Task is scheduled")
        let operationID = try XCTUnwrap(store.frozenCommitOperationId)
        XCTAssertFalse(store.canDismiss)
        XCTAssertFalse(store.canReplaceImages)
        store.launchCommit()
        store.clearMemory()
        store.setImages([Data([9])])
        await store.startRecognition()
        await store.retryParseUsingCachedOCR()
        XCTAssertEqual(store.frozenCommitOperationId, operationID)
        XCTAssertEqual(store.sourceImages.map(\.id), ["photo-a"])
        await fulfillment(of: [started], timeout: 3)
        resume?.resume(returning: BillBatchCommitResponse(operationId: operationID, count: 1))
        try await waitUntil { store.stage == .committed(count: 1) }
        XCTAssertEqual(committer.requests.count, 1)
        XCTAssertTrue(store.canDismiss)
    }

    func testTimeoutRetainsTheExactFrozenPayloadThroughCloseReselectAndEditAttempts() async throws {
        let committer = AuditCommitter { _, _ in throw URLError(.timedOut) }
        var revisions = 0
        let store = makeStore(committer: committer, notify: { revisions += 1 })
        store.setSourceImages([BillImportSourceImage(id: "photo-a", data: Data([1]))])
        await store.startRecognition()
        await store.commitSelected()
        let operationID = try XCTUnwrap(store.frozenCommitOperationId)
        XCTAssertEqual(store.stage, .review)
        XCTAssertFalse(store.canDismiss)
        XCTAssertFalse(store.canReplaceImages)
        var edited = store.candidates[0]
        edited.amountCents = 9000
        edited.note = "must not replace the frozen payload"
        store.updateCandidate(edited)
        store.toggleSelection(id: edited.id)
        store.toggleBulkSelection()
        store.setSourceImages([BillImportSourceImage(id: "replacement", data: Data([9]))])
        store.setImages([Data([9])])
        store.removeImage(at: 0)
        store.returnToSelection()
        store.clearMemory()
        await store.startRecognition()
        await store.retryParseUsingCachedOCR()
        XCTAssertEqual(store.frozenCommitOperationId, operationID)
        XCTAssertEqual(store.sourceImages.map(\.id), ["photo-a"])
        XCTAssertEqual(store.selectedCandidates.first?.amountCents, 1990)
        XCTAssertEqual(store.selectedCandidates.first?.date, 1_797_748_518_123)
        XCTAssertEqual(revisions, 0)
        committer.handler = { op, items in BillBatchCommitResponse(operationId: op, count: items.count) }
        await store.commitSelected()
        XCTAssertEqual(store.stage, .committed(count: 1))
        XCTAssertEqual(committer.requests.map(\.operationId), [operationID, operationID])
        XCTAssertEqual(committer.requests[0].items, committer.requests[1].items)
        XCTAssertEqual(committer.requests[1].items[0].amountCents, 1990)
        XCTAssertEqual(committer.requests[1].items[0].date, 1_797_748_518_123)
        XCTAssertEqual(revisions, 1)
        XCTAssertTrue(store.sourceImages.isEmpty)
    }

    func testDefinitiveRejectionUnlocksReviewButUnconfirmedSuccessDoesNotDiscardIdempotence() async throws {
        let committer = AuditCommitter { _, _ in
            throw APIError(status: 400, code: "INVALID_BODY", message: "请检查金额。")
        }
        let store = makeStore(committer: committer)
        store.setImages([Data([1])])
        await store.startRecognition()
        await store.commitSelected()
        XCTAssertFalse(store.isCommitFrozen)
        XCTAssertTrue(store.canDismiss)
        store.toggleSelection(id: "candidate-0")
        XCTAssertTrue(store.selectedCandidates.isEmpty)
        store.toggleSelection(id: "candidate-0")
        committer.handler = { _, _ in BillBatchCommitResponse(operationId: "wrong-operation", count: 1) }
        await store.commitSelected()
        XCTAssertTrue(store.isCommitFrozen, "An unrelated receipt is not authoritative confirmation of this write")
        XCTAssertEqual(store.stage, .review)
        XCTAssertFalse(store.canDismiss)
    }

    func testLateCommitReceiptCannotNotifyOrReleaseFrozenDataForAnotherSession() async throws {
        let started = expectation(description: "Old-session commit started")
        var resume: CheckedContinuation<BillBatchCommitResponse, Error>?
        let committer = AuditCommitter { _, _ in
            started.fulfill()
            return try await withCheckedThrowingContinuation { resume = $0 }
        }
        var sessionCurrent = true
        var revisions = 0
        let store = makeStore(committer: committer, notify: { revisions += 1 },
                              isSessionCurrent: { sessionCurrent })
        store.setImages([Data([1])])
        await store.startRecognition()
        let commit = Task { await store.commitSelected() }
        await fulfillment(of: [started], timeout: 3)
        let operationID = try XCTUnwrap(store.frozenCommitOperationId)
        sessionCurrent = false
        resume?.resume(returning: BillBatchCommitResponse(operationId: operationID, count: 1))
        await commit.value
        XCTAssertEqual(revisions, 0)
        XCTAssertEqual(store.frozenCommitOperationId, operationID)
        XCTAssertNotEqual(store.stage, .committed(count: 1))
        await store.commitSelected()
        XCTAssertEqual(committer.requests.count, 1, "An old store cannot replay a write under a new session")
    }

    func testCandidateExpenseIsRedAndIncomeGreenRegardlessOfThemeAccent() {
        let expense = BillImportCandidate(dto: dto(type: 0))
        let income = BillImportCandidate(dto: dto(type: 1))
        let incomplete = BillImportCandidate(dto: dto(amount: 0, type: 1))
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                let red = UIColor(BillImportPresentation.amountTint(for: expense, palette: palette))
                let green = UIColor(BillImportPresentation.amountTint(for: income, palette: palette))
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                XCTAssertTrue(red.getRed(&r, green: &g, blue: &b, alpha: &a))
                XCTAssertGreaterThan(r, g)
                XCTAssertGreaterThan(r, b)
                XCTAssertTrue(green.getRed(&r, green: &g, blue: &b, alpha: &a))
                XCTAssertGreaterThan(g, r)
                XCTAssertGreaterThan(g, b)
                XCTAssertEqual(UIColor(BillImportPresentation.amountTint(for: incomplete, palette: palette)), UIColor(palette.warningTint))
            }
        }
    }

    func testArbitraryCategoryHexIsReadableOnTheActualUnselectedAndSelectedSurfaces() {
        for preset in AppThemePreset.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = preset.palette(for: scheme)
                for hex: Int64 in [0xFFFFFF, 0xFFFF99, 0xF2F4F3, 0x101211, 0x00FF00] {
                    let tint = LedgerCategoryVisuals.color(hexInt: hex, fallbackIndex: 0, palette: palette)
                    let foreground = UIColor(tint)
                    XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(
                        foreground: foreground, background: UIColor(palette.elevatedRow)), 4.5,
                                                "\(preset) / \(scheme) / \(hex): unselected icon must be readable")
                    let cardTint = LedgerCategoryVisuals.color(hexInt: hex, fallbackIndex: 0,
                                                               palette: palette, on: palette.cardSurface)
                    XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(
                        foreground: UIColor(cardTint), background: UIColor(palette.cardSurface)), 4.5)
                    XCTAssertGreaterThanOrEqual(AppThemePalette.contrastRatio(
                        foreground: UIColor(AppThemePalette.contrastingInk(on: tint)), background: foreground), 4.5)
                }
            }
        }
    }

    // MARK: - Boundary fixtures

    private static var reviewMetadata: LedgerMetadata {
        LedgerMetadata(categories: [
            LedgerCategory(id: "category", name: "餐饮", type: 0, parentId: nil, icon: "fork.knife", color: 0, isBuiltin: true),
            LedgerCategory(id: "income", name: "退款", type: 1, parentId: nil, icon: "refund", color: 0, isBuiltin: true)
        ], accounts: [LedgerAccount(id: "account", name: "日常账户", type: 0, initialBalanceCents: 0, isBuiltin: true)])
    }

    private func dto(index: Int = 0, amount: Int64 = 1990, date: Int64 = 1_797_748_518_123, type: Int = 0,
                     account: String? = "account", refund: Bool = false,
                     batchDuplicate: BillOCRBatchDuplicate? = nil, ledgerDuplicates: [BillOCRLedgerDuplicate] = [],
                     missing: [String] = [], defaultSelected: Bool = true) -> BillOCRCandidateDTO {
        BillOCRCandidateDTO(candidateId: "candidate-\(index)", imageIndex: index, type: type, amountCents: amount,
            date: date, categoryId: type == 0 ? "category" : "income", accountId: account, note: "咖啡", tags: [],
            isRefundCandidate: refund, missing: missing, duplicateInBatch: batchDuplicate,
            ledgerDuplicates: ledgerDuplicates, defaultSelected: defaultSelected)
    }

    private func response(_ items: [BillOCRCandidateDTO]) -> BillOCRParseResponse {
        let indices = Set(items.map(\.imageIndex)).sorted()
        return BillOCRParseResponse(items: items, imageResults: indices.map { index in
            BillOCRImageResultDTO(imageIndex: index, status: "ok", extractedCount: items.filter { $0.imageIndex == index }.count,
                                  errorCode: nil, errorMessage: nil)
        }, totalExtracted: items.count)
    }

    private func makeStore(ocr: AuditOCR? = nil, parser: AuditParser? = nil, committer: AuditCommitter? = nil,
                           notify: (() -> Void)? = nil,
                           isSessionCurrent: @escaping () -> Bool = { true }) -> BillImageImportStore {
        BillImageImportStore(ocrEngine: ocr ?? AuditOCR(), parser: parser ?? AuditParser { images, _ in
            self.response(images.map { self.dto(index: $0.index) })
        }, committer: committer ?? AuditCommitter(), loadMetadata: { Self.reviewMetadata },
           notifyLedgerChanged: notify ?? {}, isSessionCurrent: isSessionCurrent)
    }

    private func utcDate(_ value: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: value))
    }

    private func actionFrames(at size: DynamicTypeSize) async throws -> [String: CGRect] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let container = UIViewController()
        let state = BillAuditActionFrames()
        let host = UIHostingController(rootView: BillAuditActionFixture(state: state, size: size))
        window.rootViewController = container
        container.addChild(host)
        container.view.addSubview(host.view)
        host.didMove(toParent: container)
        host.view.autoresizingMask = []
        host.view.frame = CGRect(x: 0, y: 0, width: 375, height: 800)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()
        try await waitUntil { state.frames.count == 3 }
        return state.frames
    }

    private func measuredSize<V: View>(_ view: V, width: CGFloat) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<120 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Import did not reach its expected state")
        throw LedgerDataError.invalidResponse
    }

    private final class AuditOCR: BillVisionOCRProtocol {
        let handler: @MainActor ([Data]) async throws -> BillOCRExtractionSummary
        init(handler: (@MainActor ([Data]) async throws -> BillOCRExtractionSummary)? = nil) {
            self.handler = handler ?? { images in
                BillOCRExtractionSummary(payloads: images.enumerated().map { index, data in
                    BillOCRImagePayload(index: index, ocrText: "photo-\(data.first ?? 0)", sourceHint: .auto)
                }, skippedImageIndices: [])
            }
        }
        func extract(images: [Data], onProgress: @MainActor @escaping (Int, Int) -> Void) async throws -> BillOCRExtractionSummary {
            await onProgress(0, images.count)
            return try await handler(images)
        }
    }

    @MainActor private final class AuditParser: BillOCRParser {
        var handler: @MainActor ([BillOCRImagePayload], String) async throws -> BillOCRParseResponse
        init(handler: @MainActor @escaping ([BillOCRImagePayload], String) async throws -> BillOCRParseResponse) { self.handler = handler }
        func parse(images: [BillOCRImagePayload], timeZone: String) async throws -> BillOCRParseResponse {
            return try await handler(images, timeZone)
        }
    }

    @MainActor private final class AuditCommitter: BillBatchCommitClient {
        var requests: [(operationId: String, items: [BillBatchCreateItem])] = []
        var handler: @MainActor (String, [BillBatchCreateItem]) async throws -> BillBatchCommitResponse
        init(handler: (@MainActor (String, [BillBatchCreateItem]) async throws -> BillBatchCommitResponse)? = nil) {
            self.handler = handler ?? { op, items in BillBatchCommitResponse(operationId: op, count: items.count) }
        }
        func commit(operationId: String, items: [BillBatchCreateItem]) async throws -> BillBatchCommitResponse {
            requests.append((operationId, items))
            return try await handler(operationId, items)
        }
    }
}

@MainActor private final class BillAuditActionFrames: ObservableObject {
    @Published var frames: [String: CGRect] = [:]
}

private struct BillAuditActionFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

@MainActor private struct BillAuditActionFixture: View {
    @ObservedObject var state: BillAuditActionFrames
    let size: DynamicTypeSize

    var body: some View {
        VStack {
            LedgerBillActionLayout(forceVertical: size.isAccessibilitySize) {
                action("edit", title: "编辑", role: .neutral)
                action("allocate", title: "按比例拆四份", role: .accent)
                action("delete", title: "删除", role: .destructive)
            }
            .coordinateSpace(name: "bill-audit-actions")
            Spacer()
        }
        .padding(.horizontal, 36)
        .environment(\.dynamicTypeSize, size)
        .onPreferenceChange(BillAuditActionFrameKey.self) { frames in
            Task { @MainActor in state.frames = frames }
        }
    }

    private func action(_ id: String, title: String, role: JizhangGlassActionRole) -> some View {
        JizhangGlassActionButton(title: title, role: role) {}
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: BillAuditActionFrameKey.self,
                                           value: [id: proxy.frame(in: .named("bill-audit-actions"))])
                }
            }
    }
}
