import Combine
import Foundation

@MainActor protocol FamilyExportSession: AnyObject {
    func isCurrent(_ scope: FamilyScope) -> Bool
    func get<T: Decodable>(_ path: String, in scope: FamilyScope, query: [String: String]) async throws -> T
    func export(in scope: FamilyScope, fields: [String: JSONValue], operationId: String) async throws -> FamilyDownload
    func lock(_ message: String)
    func onClear(_ cleanup: @escaping @MainActor () -> Void) -> UUID
    func removeCleanup(_ id: UUID)
}

extension FamilySession: FamilyExportSession {}

/// The share sheet holds a revocable reference. Its item provider asks for the bytes
/// on demand. Only bytes already handed to the system can outlive this screen.
@MainActor final class FamilyExportShare: Identifiable {
    let id = UUID()
    private var data: Data?
    private let current: () -> Bool
    var dismiss: (() -> Void)?

    fileprivate init(_ data: Data, current: @escaping () -> Bool) {
        self.data = data
        self.current = current
    }

    func read() -> Data? { current() ? data : nil }

    fileprivate func revoke() {
        data = nil
        dismiss?()
        dismiss = nil
    }
}

@MainActor final class FamilyExportStore: ObservableObject {
    private let session: any FamilyExportSession
    private let scope: FamilyScope
    private var cleanup: UUID?
    private var operation: Task<Void, Never>?
    @Published private(set) var busy = false
    @Published private(set) var audit = FamilyAuditList()
    @Published private(set) var auditNotice: String?
    @Published private(set) var exportNotice: String?
    @Published private(set) var pending: FamilyExportRequest?
    @Published private(set) var share: FamilyExportShare?

    init(session: any FamilyExportSession, scope: FamilyScope) {
        self.session = session
        self.scope = scope
    }

    private var active: Bool { scope.role == .owner && session.isCurrent(scope) && !Task.isCancelled }
    private func current(_ id: UUID) -> Bool { cleanup == id && active }

    func open() async {
        guard active, cleanup == nil else { return }
        cleanup = session.onClear { [weak self] in self?.clear() }
        await refresh()
    }

    func close() {
        if let cleanup { session.removeCleanup(cleanup) }
        clear()
    }

    private func clear() {
        cleanup = nil
        operation?.cancel()
        operation = nil
        endSharing()
        pending = nil
        audit = FamilyAuditList()
        auditNotice = nil
        exportNotice = nil
        busy = false
    }

    func endSharing() {
        let previous = share
        share = nil
        previous?.revoke()
    }

    func refresh() async { await load(after: nil) }

    func loadMore() async {
        guard let cursor = audit.nextCursor else { return }
        await load(after: cursor)
    }

    private func load(after cursor: String?) async {
        guard active, let cleanup, !busy, pending == nil, share == nil else { return }
        await perform(id: cleanup) { await self.readAudit(after: cursor, id: cleanup) }
    }

    // Closing this page need not close the whole ledger. Cancel its network requests
    // and validation even when the initiating button task is no longer retained.
    private func perform(id: UUID, work: @escaping @MainActor () async -> Void) async {
        busy = true
        let task = Task { @MainActor in
            guard current(id) else { return }
            await work()
        }
        operation = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: { task.cancel() }
        if cleanup == id {
            operation = nil
            busy = false
        }
    }

    private func readAudit(after cursor: String?, id: UUID) async {
        guard current(id) else { return }
        auditNotice = nil
        do {
            let query = cursor.map { ["cursor": $0] } ?? [:]
            let page: FamilyAuditPage = try await session.get("/audit", in: scope, query: query)
            guard current(id) else { return }
            try audit.apply(page, after: cursor)
        } catch let failure as APIError where failure.status == 409 && failure.code == "SPACE_PAGE_CHANGED" && cursor != nil {
            guard current(id) else { return }
            audit = FamilyAuditList()
            await readAudit(after: nil, id: id)
            if current(id), auditNotice == nil { auditNotice = "记录已变化，已从第一页重新读取。" }
        } catch {
            guard current(id) else { return }
            auditNotice = "未能核对操作记录，请刷新。"
        }
    }

    func prepare(_ range: FamilyExportRange) {
        guard active, cleanup != nil, !busy, pending == nil, share == nil else { return }
        exportNotice = nil
        pending = FamilyExportRequest(scope: scope, range: range)
    }

    func cancelConfirmation(_ request: FamilyExportRequest) {
        if pending == request { pending = nil }
    }

    func confirm(_ request: FamilyExportRequest) async {
        guard pending == request, active, let cleanup, !busy else { return }
        pending = nil
        await perform(id: cleanup) { await self.run(request, id: cleanup, statusOnly: false) }
    }

    func check(_ event: FamilyAuditEvent) async {
        guard active, let cleanup, !busy, share == nil, pending == nil,
              let listed = audit.items.first(where: { $0.seq == event.seq && $0.operationId == event.operationId }),
              let request = listed.statusRequest(in: scope) else { return }
        await perform(id: cleanup) { await self.run(request, id: cleanup, statusOnly: true) }
    }

    private func run(_ request: FamilyExportRequest, id: UUID, statusOnly: Bool) async {
        exportNotice = statusOnly ? "正在核对发送状态…" : "正在接收并核对文件…"
        do {
            let response = try await send(request)
            guard current(id) else { return }
            if statusOnly || response.mimeType == "application/json" {
                let receipt = try request.receipt(from: response)
                exportNotice = "\(request.range.label) · \(receipt.rowCount) 笔 · \(receipt.delivery.label)。同一编号只查状态，下载须重新确认。"
            } else {
                // A chunked response carries no expected row count. Only after receiving a
                // valid CSV do we ask for its existing registration, using exactly its ID.
                let validation = Task.detached(priority: .userInitiated) { try request.rowCount(in: response) }
                let count = try await withTaskCancellationHandler {
                    try await validation.value
                } onCancel: { validation.cancel() }
                guard current(id) else { return }
                let status = try await send(request)
                guard current(id) else { return }
                let receipt = try request.receipt(from: status)
                guard receipt.rowCount == count else { throw FamilyExportError.invalidFile }
                if receipt.delivery == .finished {
                    exportNotice = "\(request.range.label) · \(count) 笔。已核对文件，服务器发送完成不代表已保存。"
                    share = FamilyExportShare(response.data) { [weak self] in self?.current(id) == true }
                } else {
                    exportNotice = "\(receipt.delivery.label)，已丢弃文件。请在操作记录中核对。"
                }
            }
        } catch FamilyExportError.scope {
            if current(id) { session.lock("导出信息与当前账本不符，请重新选择账本。") }
            return
        } catch {
            guard current(id) else { return }
            if let failure = error as? APIError, failure.status == 409 {
                exportNotice = "账本或请求已变化，未分享文件。请核对操作记录，重新选择范围并确认。"
            } else {
                exportNotice = "无法核实完整文件，未分享。请在操作记录中核对发送状态。"
            }
        }
        await readAudit(after: nil, id: id)
    }

    private func send(_ request: FamilyExportRequest) async throws -> FamilyDownload {
        try await session.export(in: scope, fields: request.fields, operationId: request.operationId)
    }
}
