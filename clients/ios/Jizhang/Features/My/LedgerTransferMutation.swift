import Foundation
import Combine
import CryptoKit

/// The only write that may be retried is the exact one the user confirmed.
struct LedgerTransferWrite: Codable, Equatable {
    enum Action: Codable, Equatable {
        case create
        case edit(String)
        case delete(String)

        var target: String? {
            switch self {
            case .create: return nil
            case .edit(let id), .delete(let id): return id
            }
        }
        var method: String {
            switch self {
            case .create: return "POST"
            case .edit: return "PATCH"
            case .delete: return "DELETE"
            }
        }
        var status: Int {
            switch self {
            case .create: return 201
            case .edit: return 200
            case .delete: return 204
            }
        }
        var title: String {
            switch self {
            case .create: return "新建转账"
            case .edit: return "编辑转账"
            case .delete: return "删除转账"
            }
        }
    }

    let id: UUID
    let action: Action
    let fields: LedgerTransferFields
    let accountNames: String
    let supportsReplay: Bool
    var offline: LedgerTransferReferences?

    var operationId: String { id.uuidString.lowercased() }
    var queued: Bool { offline?.queued == true }
    var path: String {
        if offline != nil { return "/offline/transfers" }
        return action.target.map { "/transfers/" + LedgerURL.segment($0) } ?? "/transfers"
    }
    var body: JSONValue {
        var values: [String: JSONValue] = action.method == "DELETE" ? [:] : fields.values
        values["operationId"] = .string(operationId)
        if let offline {
            values["expectedUserId"] = .string(offline.userID)
            values["expectedFromAccountUpdatedAt"] = .integer(offline.fromVersion)
            values["expectedToAccountUpdatedAt"] = .integer(offline.toVersion)
        }
        return .object(values)
    }

    struct Receipt: Decodable {
        let operationId: UUID
        let method: String
        let resource: String
        let statusCode: Int
        let response: JSONValue
    }

    func matches(_ receipt: Receipt) -> Bool {
        receipt.operationId == id && receipt.method == action.method &&
        receipt.resource == "/api/v1" + path && receipt.statusCode == action.status &&
        matchesResponse(receipt.response)
    }

    func matchesResponse(_ response: JSONValue) -> Bool {
        if case .delete = action { return response == .null }
        guard let row = try? response.decode(LedgerTransfer.self),
              !row.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              action.target == nil || action.target == row.id else { return false }
        return fields == LedgerTransferFields(row)
    }
}

/// One unresolved transfer per server and immutable account. Never place this file
/// in the widget container or include it in a device backup.
private struct TransferCheckpoint {
    let file: URL
    let scope: String
    let userID: String

    init(server: URL, userID: String, directory: URL?) {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jizhang/Transfers", isDirectory: true)
        let bytes = Data((server.absoluteString + "\n" + userID).utf8)
        self.userID = userID
        scope = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        file = root.appendingPathComponent(scope + ".json")
    }

    private static var invalidJournal: DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: "Invalid local transfer record"))
    }

    func read() throws -> LedgerTransferJournal {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return LedgerTransferJournal(scope: scope)
        }
        let decoder = JSONDecoder()
        let journal: LedgerTransferJournal
        do {
            journal = try decoder.decode(LedgerTransferJournal.self, from: data)
        } catch DecodingError.keyNotFound(let key, _) where key.stringValue == "scope" {
            // Previous versions stored the single, already attempted write directly.
            let legacy = try decoder.decode(LedgerTransferWrite.self, from: data)
            guard legacy.offline == nil else { throw Self.invalidJournal }
            return LedgerTransferJournal(scope: scope, pending: legacy)
        }
        let ids = Set(journal.entries.map(\.id))
        guard journal.scope == scope, ids.count == journal.entries.count,
              journal.pending.map({ !ids.contains($0.id) }) ?? true else { throw Self.invalidJournal }
        if let write = journal.pending, let offline = write.offline {
            guard offline.userID == userID, write.action == .create, write.supportsReplay,
                  write.fields.fromAccountId != write.fields.toAccountId,
                  !write.fields.fromAccountId.isEmpty, !write.fields.toAccountId.isEmpty,
                  (1...9_007_199_254_740_991).contains(write.fields.amountCents) else {
                throw Self.invalidJournal
            }
        }
        return journal
    }

    func replace(_ current: LedgerTransferJournal, with next: LedgerTransferJournal) throws {
        guard try read() == current else { throw LedgerOfflineError.changed }
        if next.entries.isEmpty && next.pending == nil {
            try FileManager.default.removeItem(at: file)
            return
        }
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        let data: Data
        if next.entries.isEmpty, let write = next.pending, write.offline == nil {
            data = try JSONEncoder().encode(write)
        } else {
            data = try JSONEncoder().encode(next)
        }
        try data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    func removeUnreadableRecord() throws {
        // A locked file or a valid record written by a different window must survive.
        do {
            _ = try read()
            throw LedgerDataError.invalidResponse
        } catch is DecodingError {
            try FileManager.default.removeItem(at: file)
        }
    }
}

@MainActor final class LedgerTransferMutation: ObservableObject {
    @Published private var journal: LedgerTransferJournal
    var pending: LedgerTransferWrite? { journal.pending }
    var entries: [LedgerLocalTransfer] { journal.entries }
    var outstanding: Int { entries.filter { $0.status != .posted }.count + (pending == nil ? 0 : 1) }
    private var active = true
    @Published private(set) var busy = false
    @Published private(set) var canRetry = false
    @Published private(set) var notice: String?
    @Published private(set) var storageUnavailable = false
    @Published private(set) var unreadableRecord = false
    private let owner: UUID
    private let userID: String?
    private let checkpoint: TransferCheckpoint?

    var locked: Bool { !active || busy || pending != nil || storageUnavailable }

    init(api: APIClient, userID: String?, directory: URL? = nil) {
        owner = api.identity
        self.userID = userID
        // Never associate a legacy login with a mutable display name.
        checkpoint = userID.map { TransferCheckpoint(server: api.baseURL, userID: $0, directory: directory) }
        journal = LedgerTransferJournal(scope: checkpoint?.scope ?? "")
        restore()
    }

    func deactivate() {
        active = false
        journal = LedgerTransferJournal(scope: journal.scope)
        canRetry = false
        notice = nil
    }

    private func persist(_ next: LedgerTransferJournal) throws {
        guard active, !storageUnavailable else { throw LedgerOfflineError.unavailable }
        do {
            try checkpoint?.replace(journal, with: next)
            journal = next
        } catch let failure as LedgerOfflineError {
            throw failure
        } catch {
            // Never expose a file path or a system error in the editor.
            throw LedgerOfflineError.unavailable
        }
    }

    func restore() {
        guard active, !busy, let checkpoint else { return }
        do {
            let saved = try checkpoint.read()
            if saved.pending != pending { canRetry = false }
            journal = saved
            storageUnavailable = false
            unreadableRecord = false
            notice = nil
        } catch {
            storageUnavailable = true
            unreadableRecord = error is DecodingError
            notice = unreadableRecord ? "本机核对记录无法解析，请先核对列表和账户余额。" : "暂时无法读取待核对的转账。请解锁设备后重试。"
        }
    }

    func acknowledgeUnreadableRecord(api: APIClient) {
        guard active, owner == api.identity, !busy, unreadableRecord else { return }
        do {
            try checkpoint?.removeUnreadableRecord()
            restore()
            api.notifyLedgerChanged()
        } catch {
            restore()
            if unreadableRecord { notice = "未能清除本机记录，请检查设备存储后重试。" }
        }
    }

    private func current(_ api: APIClient) -> Bool {
        active && owner == api.identity && api.offlineBills?.transfers === self && api.hasSession
    }

    /// The editor passes the original picker snapshot, even if the account
    /// cache has since refreshed in another sheet.
    func store(_ draft: LedgerTransferDraft, replacing prior: UUID?, options: LedgerOfflineOptions,
               confirmed: Bool, api: APIClient) throws {
        guard current(api), !locked, let userID, options.transferOperationVersion == 1 else {
            throw LedgerOfflineError.changed
        }
        try options.validate(userID: userID)
        var next = journal
        try next.removeEditable(prior)
        let from = options.accounts.first { $0.id == draft.fromAccountId }
        let to = options.accounts.first { $0.id == draft.toAccountId }
        let names = (from?.name ?? "待选转出账户") + " → " + (to?.name ?? "待选转入账户")
        if confirmed {
            let fields = try draft.validated(usableAccounts: options.accounts.map(\.pickerItem))
            guard let from, let to else { throw LedgerTransferEditError.reusedAccount }
            let versions = LedgerTransferReferences(userID: userID, fromVersion: from.updatedAt,
                                                    toVersion: to.updatedAt, queued: true)
            next.pending = LedgerTransferWrite(id: UUID(), action: .create, fields: fields, accountNames: names,
                                               supportsReplay: true, offline: versions)
        } else {
            next.entries.insert(LedgerLocalTransfer(id: UUID(), status: .draft, draft: draft,
                accountNames: names, fromVersion: from?.updatedAt, toVersion: to?.updatedAt), at: 0)
        }
        try persist(next)
        canRetry = false
        notice = nil
    }

    func removeLocal(_ id: UUID, api: APIClient) throws {
        guard current(api), !busy else { throw LedgerOfflineError.changed }
        var next = journal
        if let pending, pending.id == id, pending.queued {
            next.pending = nil
        } else if let index = entries.firstIndex(where: { $0.id == id }) {
            next.entries.remove(at: index)
        } else {
            throw LedgerOfflineError.changed
        }
        try persist(next)
        if pending == nil { notice = nil }
    }

    private func supportsOffline(_ api: APIClient) async throws -> Bool {
        guard current(api), let bills = api.offlineBills else { return false }
        let result = try await bills.options(api: api)
        return !result.cached && result.values.transferOperationVersion == 1 && current(api)
    }

    /// Foreground recovery never resends a possibly delivered write.
    func resume(api: APIClient, options: LedgerOfflineOptions) async {
        guard current(api), !busy else { return }
        if storageUnavailable { restore() }
        guard let write = pending, write.offline != nil, !storageUnavailable else { return }
        if write.queued {
            guard options.userId == userID, options.transferOperationVersion == 1 else {
                notice = LedgerOfflineError.upgrade.localizedDescription
                return
            }
            busy = true
            defer { busy = false }
            _ = await sendQueued(write, api: api)
        } else {
            _ = await reconcile(api: api)
        }
    }

    private func sendQueued(_ queued: LedgerTransferWrite, api: APIClient) async -> Bool {
        guard current(api), pending == queued, queued.queued, !Task.isCancelled else { return false }
        var write = queued
        write.offline?.queued = false
        var next = journal
        next.pending = write
        do {
            // A crash after this point can only trigger a receipt lookup.
            try persist(next)
        } catch {
            notice = LedgerOfflineError.unavailable.localizedDescription
            return false
        }
        notice = nil
        return await send(write, api: api, retry: false)
    }

    private struct Capabilities: Decodable {
        let operationVersion: Int
        let userId: String
    }

    private func supportsReplay(_ api: APIClient) async throws -> Bool {
        do {
            let result: Capabilities = try await api.request("/transfers/capabilities", expectedStatus: 200)
            guard result.operationVersion == 1, result.userId == userID else { throw APIError.invalidResponse }
            return true
        } catch let error as APIError where error.status == 404 {
            return false
        }
    }

    func submit(_ action: LedgerTransferWrite.Action, fields: LedgerTransferFields,
                accountNames: String, api: APIClient) async -> Bool {
        guard owner == api.identity, !locked else { return false }
        busy = true
        notice = nil
        defer { busy = false }
        let supportsReplay: Bool
        do {
            supportsReplay = try await self.supportsReplay(api)
            try Task.checkCancellation()
        } catch {
            notice = "尚未提交。无法确认服务器的转账功能，请稍后再试。"
            return false
        }
        let write = LedgerTransferWrite(id: UUID(), action: action, fields: fields,
                                        accountNames: accountNames, supportsReplay: supportsReplay)
        do {
            var next = journal
            next.pending = write
            try persist(next)
        } catch {
            notice = "未能保存核对记录，本次转账尚未提交。请检查设备存储后重试。"
            return false
        }
        return await send(write, api: api, retry: false)
    }

    private func send(_ write: LedgerTransferWrite, api: APIClient, retry: Bool) async -> Bool {
        canRetry = false
        do {
            let response: JSONValue = try await api.request(write.path, method: write.action.method,
                                                            body: write.body, expectedStatus: write.action.status)
            try Task.checkCancellation()
            guard write.matchesResponse(response) else { throw LedgerDataError.invalidResponse }
            return finish(write, api: api)
        } catch let error as APIError where write.offline != nil &&
            ((error.status == 409 && error.code == "FINANCIAL_REVISION_CONFLICT") ||
             (error.status == 400 && ["VALIDATION", "FINANCIAL_INVALID"].contains(error.code))) {
            // These checks are performed after receipt lookup in the same transaction.
            if current(api), clear(write, as: .failed) {
                notice = "转账未入账。请在「离线转账」重新核对账户、金额和日期。"
            }
            return false
        } catch let error as APIError where write.offline == nil && !retry && error.isDefinitiveWriteRejection &&
            error.code != "FINANCIAL_OPERATION_MISMATCH" {
            if clear(write) {
                notice = error.localizedDescription
                if error.status == 404, write.action.target != nil { api.notifyLedgerChanged() }
            }
            return false
        } catch {
            // An interrupted connection, invalid response or rejected replay cannot
            // disprove a previous commit. Only a read may follow without another tap.
            guard active, !Task.isCancelled else { return false }
            return await lookup(write, api: api, retry: false)
        }
    }

    func reconcile(api: APIClient, retry: Bool = false) async -> Bool {
        guard active, owner == api.identity, !busy, !storageUnavailable, let pending,
              pending.offline == nil || current(api), !retry || canRetry else { return false }
        busy = true
        canRetry = false
        notice = nil
        defer { busy = false }
        if pending.queued {
            do {
                guard try await supportsOffline(api) else {
                    notice = "待同步。请联网并确认服务器支持离线转账。"
                    return false
                }
                return await sendQueued(pending, api: api)
            } catch {
                notice = "尚未发送。联网并恢复服务后可继续同步。"
                return false
            }
        }
        return await lookup(pending, api: api, retry: retry)
    }

    private func supportsRetry(_ write: LedgerTransferWrite, api: APIClient) async throws -> Bool {
        guard write.supportsReplay else { return false }
        return write.offline == nil ? try await supportsReplay(api) : try await supportsOffline(api)
    }

    private func lookup(_ write: LedgerTransferWrite, api: APIClient, retry: Bool) async -> Bool {
        do {
            let receipt: LedgerTransferWrite.Receipt = try await api.request(
                "/financial-planning/operations/" + write.operationId, expectedStatus: 200)
            try Task.checkCancellation()
            guard write.matches(receipt) else {
                notice = "回执与原提交不一致，请对照转账记录核实。"
                return false
            }
            return finish(write, api: api)
        } catch let error as APIError where error.status == 404 {
            // A general operations endpoint also exists on versions that ignore
            // operationId for transfers. Both the initial and current server must opt in.
            do {
                guard try await supportsRetry(write, api: api), active else {
                    notice = "服务器未确认支持转账重试。请下拉刷新转账列表，核对两个账户的余额。"
                    return false
                }
                try Task.checkCancellation()
                if retry {
                    guard let checkpoint, try checkpoint.read() == journal, pending == write else {
                        throw LedgerDataError.invalidResponse
                    }
                    return await send(write, api: api, retry: true)
                }
                canRetry = true
                notice = "暂未查到回执。可稍后核对，或用原编号重试。"
            } catch {
                notice = "暂时无法确认重试条件，请稍后再次核对。"
            }
        } catch {
            notice = "暂时无法读取回执。请联网后再次核对。"
        }
        return false
    }

    private func clear(_ write: LedgerTransferWrite, as status: LedgerLocalTransfer.Status? = nil) -> Bool {
        guard active, pending == write else { return false }
        canRetry = false
        do {
            var next = journal
            next.resolve(write, as: status)
            try persist(next)
            notice = nil
            return true
        } catch {
            notice = "本机核对记录未能清除，请重新打开转账列表核对。"
            return false
        }
    }

    private func finish(_ write: LedgerTransferWrite, api: APIClient) -> Bool {
        guard active else { return false }
        let cleared = clear(write, as: .posted)
        api.notifyLedgerChanged()
        return cleared
    }

    func acknowledgeManualCheck(api: APIClient) {
        guard active, owner == api.identity, !busy, let pending, !pending.queued else { return }
        if clear(pending) { api.notifyLedgerChanged() }
    }
}
