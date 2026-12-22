import Combine
import Foundation

struct BillImportCandidate: Identifiable, Equatable {
    let id: String
    let imageIndex: Int
    var type: LedgerBillKind?
    var amountCents: Int64?
    var date: Int64?
    var categoryId: String?
    var accountId: String?
    var note: String
    var tags: [String]
    var fundPurpose: LedgerPurpose?
    let isRefundCandidate: Bool
    let duplicateInBatch: BillOCRBatchDuplicate?
    let ledgerDuplicates: [BillOCRLedgerDuplicate]
    var selected: Bool

    var missingLabels: [String] {
        var labels: [String] = []
        if amountCents == nil || (amountCents ?? 0) <= 0 { labels.append("金额") }
        if type == nil { labels.append("类型") }
        if categoryId == nil || (categoryId ?? "").isEmpty { labels.append("分类") }
        if accountId == nil || (accountId ?? "").isEmpty { labels.append("账户") }
        if date == nil { labels.append("日期") }
        return labels
    }

    var isComplete: Bool { missingLabels.isEmpty }

    init(dto: BillOCRCandidateDTO) {
        self.id = dto.candidateId
        self.imageIndex = dto.imageIndex
        self.type = dto.type.flatMap(LedgerBillKind.init(rawValue:))
        self.amountCents = dto.amountCents
        self.date = dto.date
        self.categoryId = dto.categoryId
        self.accountId = dto.accountId
        self.note = dto.note
        self.tags = dto.tags
        self.fundPurpose = nil
        self.isRefundCandidate = dto.isRefundCandidate
        self.duplicateInBatch = dto.duplicateInBatch
        self.ledgerDuplicates = dto.ledgerDuplicates
        self.selected = dto.defaultSelected && dto.missing.isEmpty
    }

    func toBatchItem() -> BillBatchCreateItem? {
        guard let type, let amountCents, amountCents > 0,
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

    @Published private(set) var stage: BillImageImportStage = .idle
    @Published private(set) var imageDataList: [Data] = []
    @Published private(set) var cachedPayloads: [BillOCRImagePayload] = []
    @Published private(set) var skippedImageIndices: [Int] = []
    @Published private(set) var imageResults: [BillOCRImageResultDTO] = []
    @Published var candidates: [BillImportCandidate] = []
    @Published private(set) var metadata: LedgerMetadata = .empty
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsAIConfiguration = false
    @Published private(set) var frozenCommitOperationId: String?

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
            let parentIds = Set(categories.items.compactMap(\.parentId))
            let bookable = categories.items.filter { $0.type == LedgerBillKind.income.rawValue || !parentIds.contains($0.id) }
            return LedgerMetadata(categories: bookable, accounts: accounts.items)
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
    var selectedCandidates: [BillImportCandidate] { candidates.filter { $0.selected && $0.isComplete } }
    var selectedExpenseCents: Int64 {
        selectedCandidates.filter { $0.type == .expense }.compactMap(\.amountCents).reduce(0, +)
    }
    var selectedIncomeCents: Int64 {
        selectedCandidates.filter { $0.type == .income }.compactMap(\.amountCents).reduce(0, +)
    }
    var allCompleteSelected: Bool {
        let eligible = candidates.filter(\.isComplete)
        return !eligible.isEmpty && eligible.allSatisfy(\.selected)
    }
    var failedImageResults: [BillOCRImageResultDTO] {
        imageResults.filter { $0.status != "ok" }
    }

    func setImages(_ images: [Data]) {
        guard stage != .submitting else { return }
        cancelActive()
        imageDataList = Array(images.prefix(Self.maxImages))
        cachedPayloads = []
        skippedImageIndices = []
        imageResults = []
        candidates = []
        errorMessage = nil
        needsAIConfiguration = false
        clearFrozenCommit()
        stage = .idle
    }

    func removeImage(at index: Int) {
        guard imageDataList.indices.contains(index), stage == .idle else { return }
        imageDataList.remove(at: index)
        cachedPayloads = []
        errorMessage = nil
    }

    func cancelActive() {
        guard stage != .submitting else { return }
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        if case .extractingOCR = stage { stage = .idle }
        else if case .parsing = stage { stage = .idle }
    }

    func launchRecognition() {
        guard stage != .submitting else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.startRecognition()
        }
    }

    func launchRetryParse() {
        guard stage != .submitting else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.retryParseUsingCachedOCR()
        }
    }

    func launchCommit() {
        guard stage == .review else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.commitSelected()
        }
    }

    func startRecognition() async {
        guard !imageDataList.isEmpty else {
            errorMessage = BillVisionOCRError.emptySelection.localizedDescription
            return
        }
        generation &+= 1
        let ticket = generation
        errorMessage = nil
        needsAIConfiguration = false
        clearFrozenCommit()

        stage = .extractingOCR(completed: 0, total: imageDataList.count)
        do {
            let summary = try await ocrEngine.extract(images: imageDataList) { [weak self] done, total in
                guard let self, self.generation == ticket else { return }
                self.stage = .extractingOCR(completed: done, total: total)
            }
            guard generation == ticket, isSessionCurrent(), !Task.isCancelled else { return }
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
        let payloads = cachedPayloads
        let tz = timeZoneIdentifier()
        stage = .parsing(imageCount: payloads.count)
        do {
            async let metaTask = loadMetadata()
            async let parseTask = parser.parse(images: payloads, timeZone: tz)
            let (loadedMeta, response) = try await (metaTask, parseTask)
            guard generation == ticket, isSessionCurrent(), !Task.isCancelled else { return }
            metadata = loadedMeta
            imageResults = response.imageResults
            candidates = response.items.map(BillImportCandidate.init(dto:))
            stage = .review
        } catch is CancellationError {
            return
        } catch {
            guard generation == ticket, isSessionCurrent() else { return }
            stage = .idle
            applyParseError(error)
        }
    }

    func toggleSelection(id: String) {
        guard !isCommitFrozen, let idx = candidates.firstIndex(where: { $0.id == id }) else { return }
        guard candidates[idx].isComplete else { return }
        candidates[idx].selected.toggle()
    }

    func toggleSelectAllComplete() {
        guard !isCommitFrozen else { return }
        let target = !allCompleteSelected
        for idx in candidates.indices where candidates[idx].isComplete {
            candidates[idx].selected = target
        }
    }

    func updateCandidate(_ updated: BillImportCandidate) {
        guard !isCommitFrozen, let idx = candidates.firstIndex(where: { $0.id == updated.id }) else { return }
        var next = updated
        if !next.isComplete {
            next.selected = false
        }
        candidates[idx] = next
    }

    func commitSelected() async {
        guard stage == .review else { return }

        let operationId: String
        let payloadItems: [BillBatchCreateItem]
        if let frozenOp = frozenCommitOperationId, let frozenItems = frozenCommitItems {
            operationId = frozenOp
            payloadItems = frozenItems
        } else {
            let built = selectedCandidates.compactMap { $0.toBatchItem() }
            guard !built.isEmpty else {
                errorMessage = "请至少勾选一条完整账单后再确认入账。"
                return
            }
            operationId = UUID().uuidString.lowercased()
            payloadItems = built
            frozenCommitOperationId = operationId
            frozenCommitItems = payloadItems
        }

        generation &+= 1
        let ticket = generation
        errorMessage = nil
        stage = .submitting

        do {
            let response = try await committer.commit(operationId: operationId, items: payloadItems)
            guard generation == ticket, isSessionCurrent(), !Task.isCancelled else { return }
            clearFrozenCommit()
            imageDataList = []
            cachedPayloads = []
            notifyLedgerChanged()
            stage = .committed(count: response.count)
        } catch is CancellationError {
            return
        } catch {
            guard generation == ticket, isSessionCurrent() else { return }
            stage = .review
            if let apiError = error as? APIError, (400...499).contains(apiError.status), apiError.status != 408 {
                clearFrozenCommit()
                errorMessage = apiError.message
            } else {
                errorMessage = "网络波动导致结果未确认，请点击下方「重试确认」，不会重复记账。"
            }
        }
    }

    func clearMemory() {
        cancelActive()
        imageDataList = []
        cachedPayloads = []
        candidates = []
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
