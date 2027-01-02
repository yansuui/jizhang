import Combine
import Foundation

/// Stable local photo identity. The server receives only contiguous OCR indices, never photo IDs.
struct BillImportSourceImage: Identifiable, Equatable {
    let id: String
    let data: Data
}

enum BillImportWarning: Equatable, Identifiable {
    case missing([String])
    case ledgerDuplicate
    case batchDuplicate(imageIndex: Int)
    case refund

    var id: String {
        switch self {
        case .missing: return "missing"
        case .ledgerDuplicate: return "ledger-duplicate"
        case .batchDuplicate: return "batch-duplicate"
        case .refund: return "refund"
        }
    }
}

struct BillImportCandidate: Identifiable, Equatable {
    let id: String
    let imageIndex: Int
    let sourceImageID: String?
    var type: LedgerBillKind?
    var amountCents: Int64?
    var date: Int64?
    var categoryId: String?
    var categorySuggested: Bool
    var accountId: String?
    var note: String
    var tags: [String]
    var fundPurpose: LedgerPurpose?
    let isRefundCandidate: Bool
    let duplicateInBatch: BillOCRBatchDuplicate?
    let ledgerDuplicates: [BillOCRLedgerDuplicate]
    var selected: Bool

    private var validAmount: Int64? {
        guard let amountCents, (1...LedgerDaySummaryPage.maximumCents).contains(amountCents) else { return nil }
        return amountCents
    }

    var missingLabels: [String] {
        var labels: [String] = []
        if validAmount == nil { labels.append("金额") }
        if type == nil { labels.append("类型") }
        if categoryId == nil || (categoryId ?? "").isEmpty { labels.append("分类") }
        if accountId == nil || (accountId ?? "").isEmpty { labels.append("账户") }
        if date == nil { labels.append("日期") }
        return labels
    }

    var isComplete: Bool { missingLabels.isEmpty }

    // A fallback category, refund or possible duplicate needs an individual decision.
    var isBulkSelectable: Bool {
        isComplete && !categorySuggested && !isRefundCandidate && duplicateInBatch == nil && ledgerDuplicates.isEmpty
    }

    /// Notices are independent: missing fields must not conceal duplicate/refund review warnings.
    var warnings: [BillImportWarning] {
        var result: [BillImportWarning] = []
        if !isComplete { result.append(.missing(missingLabels)) }
        if !ledgerDuplicates.isEmpty { result.append(.ledgerDuplicate) }
        if let duplicateInBatch { result.append(.batchDuplicate(imageIndex: duplicateInBatch.matchedImageIndex)) }
        if isRefundCandidate { result.append(.refund) }
        return result
    }

    init(dto: BillOCRCandidateDTO, sourceImageID: String? = nil) {
        self.id = dto.candidateId
        self.imageIndex = dto.imageIndex
        self.sourceImageID = sourceImageID
        self.type = dto.type.flatMap(LedgerBillKind.init(rawValue:))
        self.amountCents = dto.amountCents
        self.date = dto.date
        self.categoryId = dto.categoryId
        self.categorySuggested = dto.categorySuggested == true && dto.categoryId != nil
        self.accountId = dto.accountId
        self.note = dto.note
        self.tags = dto.tags
        self.fundPurpose = nil
        self.isRefundCandidate = dto.isRefundCandidate
        self.duplicateInBatch = dto.duplicateInBatch
        self.ledgerDuplicates = dto.ledgerDuplicates
        self.selected = false
        // Duplicates/refunds remain opt-in even if an upstream response incorrectly defaults them on.
        self.selected = dto.defaultSelected && dto.missing.isEmpty && isBulkSelectable
    }

    func toBatchItem() -> BillBatchCreateItem? {
        guard let type, let amountCents = validAmount,
              let categoryId, !categoryId.isEmpty,
              let accountId, !accountId.isEmpty,
              let date else { return nil }
        return BillBatchCreateItem(
            type: type,
            amountCents: amountCents,
            categoryId: categoryId,
            accountId: accountId,
            date: date,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            tags: tags,
            fundPurpose: type == .expense ? fundPurpose : nil
        )
    }
}

extension LedgerMetadata {
    /// Keep parent names in labels so identically named children can be distinguished.
    var forBillReview: LedgerMetadata {
        var names: [String: String] = [:]
        for category in categories { names[category.id] = category.name }
        let choices = LedgerCategory.bookable(in: categories).map { category in
            guard let parentID = category.parentId, let parent = names[parentID] else { return category }
            return LedgerCategory(id: category.id, name: parent + " / " + category.name, type: category.type,
                                  parentId: parentID, icon: category.icon, color: category.color, isBuiltin: category.isBuiltin)
        }
        return LedgerMetadata(categories: choices, accounts: accounts)
    }

    func acceptsCategory(_ id: String?, for type: LedgerBillKind?) -> Bool {
        guard let id, let type, !id.isEmpty else { return false }
        return categories.contains { $0.id == id && $0.type == type.rawValue }
    }
}

enum BillImageImportStage: Equatable {
    case idle
    case extractingOCR(completed: Int, total: Int)
    case parsing(imageCount: Int)
    case review
    case submitting
    case committed(count: Int)
}

@MainActor
final class BillImageImportStore: ObservableObject {
    static let maxImages = 10
    private static let maxCandidates = 100

    @Published private(set) var stage: BillImageImportStage = .idle
    @Published private(set) var sourceImages: [BillImportSourceImage] = []
    var imageDataList: [Data] { sourceImages.map(\.data) }
    @Published private(set) var cachedPayloads: [BillOCRImagePayload] = []
    @Published private(set) var skippedImageIndices: [Int] = []
    @Published private(set) var imageResults: [BillOCRImageResultDTO] = []
    @Published private(set) var candidates: [BillImportCandidate] = []
    @Published private(set) var skippedSpecialPayments = false
    @Published private(set) var metadata: LedgerMetadata = .empty
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsAIConfiguration = false
    @Published private(set) var frozenCommitOperationId: String?

    private var paymentPreferences: PaymentCapturePreferences?
    var isPaymentCapture: Bool { paymentPreferences != nil }
    private var frozenCommitItems: [BillBatchCreateItem]?
    private var generation = 0
    private var activeTask: Task<Void, Never>?

    private let ocrEngine: BillVisionOCRProtocol
    private let parser: BillOCRParser
    private let committer: BillBatchCommitClient
    private let loadMetadata: @MainActor () async throws -> LedgerMetadata
    private let notifyLedgerChanged: () -> Void
    private let isSessionCurrent: () -> Bool
    private let timeZoneIdentifier: () -> String

    deinit {
        activeTask?.cancel()
    }

    init(
        api: APIClient,
        ocrEngine: BillVisionOCRProtocol = BillVisionOCR(),
        parser: BillOCRParser? = nil,
        committer: BillBatchCommitClient? = nil
    ) {
        let ownerIdentity = api.identity
        self.ocrEngine = ocrEngine
        self.parser = parser ?? ServerAIBillOCRParser(api: api)
        self.committer = committer ?? ServerBillBatchCommitClient(api: api)
        self.loadMetadata = {
            let categories: LedgerPage<LedgerCategory> = try await api.request("/categories")
            let accounts: LedgerPage<LedgerAccount> = try await api.request("/accounts")
            return LedgerMetadata(categories: categories.items, accounts: accounts.items)
        }
        self.notifyLedgerChanged = { api.notifyLedgerChanged() }
        self.isSessionCurrent = { api.identity == ownerIdentity && api.hasSession }
        self.timeZoneIdentifier = { LedgerBillDates.summaryTimeZone }
    }

    init(
        ocrEngine: BillVisionOCRProtocol,
        parser: BillOCRParser,
        committer: BillBatchCommitClient,
        loadMetadata: @escaping @MainActor () async throws -> LedgerMetadata,
        notifyLedgerChanged: @escaping () -> Void,
        isSessionCurrent: @escaping () -> Bool = { true },
        timeZoneIdentifier: @escaping () -> String = { "Asia/Shanghai" }
    ) {
        self.ocrEngine = ocrEngine
        self.parser = parser
        self.committer = committer
        self.loadMetadata = loadMetadata
        self.notifyLedgerChanged = notifyLedgerChanged
        self.isSessionCurrent = isSessionCurrent
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    var isCommitFrozen: Bool { frozenCommitOperationId != nil }
    /// An uncertain write must be retried with its frozen operation, not dismissed or reselected.
    var canDismiss: Bool { stage != .submitting && !isCommitFrozen }
    var canReplaceImages: Bool { stage != .submitting && !isCommitFrozen }
    var canEditCandidates: Bool { stage == .review && !isCommitFrozen }
    var selectedCandidates: [BillImportCandidate] { candidates.filter { $0.selected && $0.isComplete } }
    var selectedExpenseCents: Int64 {
        selectedCandidates.filter { $0.type == .expense }.compactMap(\.amountCents).reduce(0, +)
    }
    var selectedIncomeCents: Int64 {
        selectedCandidates.filter { $0.type == .income }.compactMap(\.amountCents).reduce(0, +)
    }
    var isBulkSelectionActive: Bool {
        let eligible = candidates.filter(\.isBulkSelectable)
        return !eligible.isEmpty && eligible.allSatisfy(\.selected)
    }
    var failedImageResults: [BillOCRImageResultDTO] {
        imageResults.filter { $0.status != "ok" }
    }

    @discardableResult
    func setPaymentImage(_ data: Data, preferences: PaymentCapturePreferences) -> Bool {
        guard stage == .idle, sourceImages.isEmpty, isSessionCurrent() else { return false }
        guard preferences.enabled, !data.isEmpty else {
            errorMessage = (data.isEmpty ? PaymentCaptureError.invalidImage : .disabled).localizedDescription
            return false
        }
        setImages([data])
        paymentPreferences = preferences
        return true
    }

    func setImages(_ images: [Data]) {
        guard canReplaceImages else { return }
        setSourceImages(images.map { BillImportSourceImage(id: UUID().uuidString.lowercased(), data: $0) })
    }

    func setSourceImages(_ images: [BillImportSourceImage]) {
        guard canReplaceImages else { return }
        cancelActive()
        paymentPreferences = nil
        var ids: Set<String> = []
        sourceImages = Array(images.filter { !$0.id.isEmpty && !$0.data.isEmpty && ids.insert($0.id).inserted }
            .prefix(Self.maxImages))
        resetReview()
        stage = .idle
    }

    func removeImage(at index: Int) {
        guard canReplaceImages, sourceImages.indices.contains(index), stage == .idle else { return }
        var remaining = sourceImages
        remaining.remove(at: index)
        setSourceImages(remaining)
    }

    func returnToSelection() {
        guard stage == .review, canReplaceImages else { return }
        // Keep the surviving picker identities, but invalidate every derived OCR/candidate index.
        cancelActive()
        resetReview()
        stage = .idle
    }

    func cancelActive() {
        guard stage != .submitting, !isCommitFrozen else { return }
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        if case .extractingOCR = stage { stage = .idle }
        else if case .parsing = stage { stage = .idle }
    }

    func launchRecognition() {
        guard stage == .idle, !isCommitFrozen else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in await self?.startRecognition() }
    }

    func launchRetryParse() {
        guard stage == .idle, !isCommitFrozen else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in await self?.retryParseUsingCachedOCR() }
    }

    func launchCommit() {
        // Freeze and enter .submitting synchronously, before scheduling the network task. A second
        // tap must never cancel a task which may already have written an authoritative transaction.
        guard let commit = prepareCommit() else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in await self?.performCommit(commit) }
    }

    func startRecognition() async {
        guard stage == .idle, !isCommitFrozen, isSessionCurrent(), !Task.isCancelled else { return }
        let images = imageDataList
        guard !images.isEmpty else {
            errorMessage = BillVisionOCRError.emptySelection.localizedDescription
            return
        }
        generation &+= 1
        let ticket = generation
        resetReview()

        stage = .extractingOCR(completed: 0, total: images.count)
        defer {
            // A caller can cancel without going through cancelActive(), and an OCR provider may
            // still return normally. Do not leave that current selection behind a busy spinner.
            if generation == ticket, isSessionCurrent(), case .extractingOCR = stage { stage = .idle }
        }
        do {
            let summary = try await ocrEngine.extract(images: images) { [weak self] done, total in
                guard let self, self.generation == ticket, self.isSessionCurrent(), !Task.isCancelled else { return }
                self.stage = .extractingOCR(completed: done, total: total)
            }
            guard generation == ticket, isSessionCurrent(), !Task.isCancelled else { return }
            let indices = summary.payloads.map(\.index)
            guard !indices.isEmpty, Set(indices).count == indices.count,
                  indices.allSatisfy({ sourceImages.indices.contains($0) }),
                  summary.skippedImageIndices.allSatisfy({ sourceImages.indices.contains($0) }),
                  Set(indices).isDisjoint(with: Set(summary.skippedImageIndices)) else {
                throw LedgerDataError.invalidResponse
            }
            if let paymentPreferences {
                guard paymentPreferences.enabled else { throw PaymentCaptureError.disabled }
                // A back tap can occur on the wrong screen. Check locally *before*
                // retaining OCR for retry or sending any text to the parser.
                try PaymentCapture.validate(summary.payloads[0].ocrText)
            }
            cachedPayloads = summary.payloads
            skippedImageIndices = summary.skippedImageIndices
            await runParse(ticket: ticket)
        } catch is CancellationError {
            return
        } catch {
            guard generation == ticket, isSessionCurrent() else { return }
            stage = .idle
            errorMessage = error.localizedDescription
        }
    }

    /// Re-runs AI parsing using cached on-device OCR payloads without re-running Vision.
    func retryParseUsingCachedOCR() async {
        guard stage == .idle, !isCommitFrozen, isSessionCurrent(), !Task.isCancelled else { return }
        guard !cachedPayloads.isEmpty else {
            await startRecognition()
            return
        }
        generation &+= 1
        let ticket = generation
        errorMessage = nil
        needsAIConfiguration = false
        await runParse(ticket: ticket)
    }

    private func runParse(ticket: Int) async {
        guard paymentPreferences?.enabled != false else {
            errorMessage = PaymentCaptureError.disabled.localizedDescription
            return
        }
        let payloads = cachedPayloads
        let tz = timeZoneIdentifier()
        stage = .parsing(imageCount: payloads.count)
        defer {
            // Retain cached OCR on cancellation so an explicit retry does not need Vision again.
            if generation == ticket, isSessionCurrent(), case .parsing = stage { stage = .idle }
        }
        do {
            // Access both dependencies on their owning actor while the two requests run concurrently.
            async let metaTask = { @MainActor in try await self.loadMetadata() }()
            async let parseTask = { @MainActor in try await self.parser.parse(images: payloads, timeZone: tz) }()
            let (loadedMeta, response) = try await (metaTask, parseTask)
            guard generation == ticket, isSessionCurrent(), !Task.isCancelled else { return }
            let parsedIndices = Set(payloads.map(\.index))
            // Bound both count and per-item cents before adding selected amounts. This also
            // keeps a partial provider response from presenting a failed image as a valid bill.
            let perImage = Dictionary(grouping: response.items, by: \.imageIndex)
            guard response.items.count <= Self.maxCandidates, response.totalExtracted == response.items.count,
                  Set(response.items.map(\.candidateId)).count == response.items.count,
                  response.items.allSatisfy({ !$0.candidateId.isEmpty && parsedIndices.contains($0.imageIndex)
                      && sourceImages.indices.contains($0.imageIndex)
                      && ($0.duplicateInBatch.map { parsedIndices.contains($0.matchedImageIndex) } ?? true) }),
                  response.imageResults.count == parsedIndices.count,
                  Set(response.imageResults.map(\.imageIndex)) == parsedIndices,
                  response.imageResults.allSatisfy({ result in
                      let count = perImage[result.imageIndex]?.count ?? 0
                      return result.extractedCount == count &&
                          (result.status == "ok" || (result.status == "failed" && count == 0))
                  }) else {
                throw LedgerDataError.invalidResponse
            }
            var reviewItems = response.items
            if isPaymentCapture {
                reviewItems.removeAll { $0.isRefundCandidate || $0.note.contains("退款") || $0.note.contains("转账") }
                if reviewItems.isEmpty, let first = response.items.first {
                    throw first.note.contains("转账") ? PaymentCaptureError.transfer : PaymentCaptureError.refund
                }
                let text = payloads[0].ocrText.replacingOccurrences(of: "申请退款", with: "")
                skippedSpecialPayments = reviewItems.count < response.items.count || text.contains("转账") || text.contains("退款")
            }
            metadata = loadedMeta.forBillReview
            imageResults = response.imageResults
            candidates = reviewItems.map { dto in
                var item = BillImportCandidate(dto: dto, sourceImageID: sourceImages[dto.imageIndex].id)
                if !metadata.acceptsCategory(item.categoryId, for: item.type) {
                    item.categoryId = nil
                    item.categorySuggested = false
                    item.selected = false
                }
                if isPaymentCapture {
                    // A platform logo or a payment method elsewhere on the screen
                    // does not identify the account for this particular row.
                    let text = payloads[0].ocrText
                    let singlePayment = response.items.count == 1 && !skippedSpecialPayments
                    let hasAccountEvidence = singlePayment && metadata.accounts.contains { account in
                        let name = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        return account.id == item.accountId && account.disabled != true && name.count >= 2
                            && !["微信", "支付宝", "微信支付", "支付宝支付"].contains(name) && text.contains(name)
                    }
                    if !hasAccountEvidence {
                        item.accountId = nil
                        item.selected = false
                    }
                }
                return item
            }
            stage = .review
        } catch is CancellationError {
            return
        } catch {
            guard generation == ticket, isSessionCurrent() else { return }
            stage = .idle
            applyParseError(error)
        }
    }

    func previousChoice(for item: BillImportCandidate) -> PaymentCapturePreferences.Choice? {
        guard let source = cachedPayloads.first?.sourceHint else { return nil }
        return paymentPreferences?.suggestion(for: item, source: source, metadata: metadata)
    }

    func applyPreviousChoice(id: String) {
        guard canEditCandidates, var item = candidates.first(where: { $0.id == id }),
              let choice = previousChoice(for: item) else { return }
        item.accountId = choice.account
        item.categoryId = choice.category
        item.categorySuggested = false
        updateCandidate(item)
    }

    func toggleSelection(id: String) {
        guard canEditCandidates, let idx = candidates.firstIndex(where: { $0.id == id }) else { return }
        guard candidates[idx].isComplete else { return }
        candidates[idx].selected.toggle()
    }

    func toggleBulkSelection() {
        guard canEditCandidates else { return }
        let target = !isBulkSelectionActive
        for idx in candidates.indices where candidates[idx].isBulkSelectable {
            candidates[idx].selected = target
        }
    }

    func chooseCategory(_ categoryID: String, for id: String) {
        guard canEditCandidates, var item = candidates.first(where: { $0.id == id }),
              metadata.acceptsCategory(categoryID, for: item.type) else { return }
        item.categoryId = categoryID
        item.categorySuggested = false
        updateCandidate(item)
    }

    @discardableResult
    func updateCandidate(_ updated: BillImportCandidate) -> Bool {
        guard canEditCandidates, let idx = candidates.firstIndex(where: { $0.id == updated.id }),
              updated.imageIndex == candidates[idx].imageIndex,
              updated.sourceImageID == candidates[idx].sourceImageID else { return false }
        guard updated.categoryId == nil || metadata.acceptsCategory(updated.categoryId, for: updated.type) else { return false }
        var next = updated
        let original = candidates[idx]
        if next.categoryId != original.categoryId { next.categorySuggested = false }
        next.selected = next.isComplete && (original.selected || (!original.isComplete && next.isBulkSelectable))
        candidates[idx] = next
        return true
    }

    private struct PendingCommit {
        let operationId: String
        let items: [BillBatchCreateItem]
        let ticket: Int
    }

    func commitSelected() async {
        guard let commit = prepareCommit() else { return }
        await performCommit(commit)
    }

    private func prepareCommit() -> PendingCommit? {
        guard stage == .review, isSessionCurrent(), !Task.isCancelled else { return nil }

        let operationId: String
        let payloadItems: [BillBatchCreateItem]
        if let frozenOp = frozenCommitOperationId, let frozenItems = frozenCommitItems {
            operationId = frozenOp
            payloadItems = frozenItems
        } else {
            let built = selectedCandidates.compactMap { $0.toBatchItem() }
            guard !built.isEmpty else {
                errorMessage = "请至少勾选一条完整账单后再确认入账。"
                return nil
            }
            operationId = UUID().uuidString.lowercased()
            payloadItems = built
            frozenCommitOperationId = operationId
            frozenCommitItems = payloadItems
        }

        generation &+= 1
        errorMessage = nil
        stage = .submitting
        return PendingCommit(operationId: operationId, items: payloadItems, ticket: generation)
    }

    private func performCommit(_ commit: PendingCommit) async {
        guard generation == commit.ticket, stage == .submitting, isSessionCurrent() else { return }
        do {
            try Task.checkCancellation()
            let response = try await committer.commit(operationId: commit.operationId, items: commit.items)
            guard generation == commit.ticket, isSessionCurrent() else { return }
            // Only this operation's authoritative receipt releases the frozen payload. An invalid
            // response is uncertain, just like a timeout, and must remain safely replayable.
            guard response.operationId == commit.operationId, response.count == commit.items.count else {
                throw LedgerDataError.invalidResponse
            }
            if let paymentPreferences, let source = cachedPayloads.first?.sourceHint {
                // Selections are frozen until this receipt arrives. Match the submitted rows,
                // including a single selection from the middle of a list.
                for (candidate, item) in zip(selectedCandidates, commit.items)
                    where candidate.ledgerDuplicates.isEmpty && candidate.duplicateInBatch == nil && !candidate.isRefundCandidate {
                    paymentPreferences.record(item, source: source)
                }
            }
            paymentPreferences = nil
            sourceImages = []
            resetReview()
            notifyLedgerChanged()
            stage = .committed(count: response.count)
        } catch {
            guard generation == commit.ticket, isSessionCurrent() else { return }
            stage = .review
            if let apiError = error as? APIError, apiError.isDefinitiveWriteRejection {
                clearFrozenCommit()
                errorMessage = apiError.message
            } else {
                errorMessage = "记账结果尚未确认，请稍后点击「重试确认」，不会重复记账。"
            }
        }
    }

    func clearMemory() {
        guard canDismiss else { return }
        cancelActive()
        paymentPreferences = nil
        sourceImages = []
        resetReview()
        stage = .idle
    }

    private func resetReview() {
        cachedPayloads = []
        skippedImageIndices = []
        imageResults = []
        skippedSpecialPayments = false
        candidates = []
        metadata = .empty
        errorMessage = nil
        needsAIConfiguration = false
        clearFrozenCommit()
    }

    private func clearFrozenCommit() {
        frozenCommitOperationId = nil
        frozenCommitItems = nil
    }

    private func applyParseError(_ error: Error) {
        if let apiError = error as? APIError {
            needsAIConfiguration = ["AI_NOT_CONFIGURED", "AI_ENCRYPTION_KEY_REQUIRED", "AI_SECRET_UNAVAILABLE"].contains(apiError.code)
            errorMessage = apiError.message
        } else {
            errorMessage = error.localizedDescription
        }
    }
}
