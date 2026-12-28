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

    var operationId: String { id.uuidString.lowercased() }
    var path: String { action.target.map { "/transfers/" + LedgerURL.segment($0) } ?? "/transfers" }
    var body: JSONValue {
        var values: [String: JSONValue] = action.method == "DELETE" ? [:] : fields.values
        values["operationId"] = .string(operationId)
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

    init(server: URL, userID: String, directory: URL?) {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jizhang/Transfers", isDirectory: true)
        let bytes = Data((server.absoluteString + "\n" + userID).utf8)
        let scope = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        file = root.appendingPathComponent(scope + ".json")
    }

    func read() throws -> LedgerTransferWrite? {
        do {
            return try JSONDecoder().decode(LedgerTransferWrite.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func save(_ write: LedgerTransferWrite) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        try JSONEncoder().encode(write).write(to: file, options: [.atomic, .completeFileProtection])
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

    func remove(_ write: LedgerTransferWrite) throws {
        guard try read() == write else { throw LedgerDataError.invalidResponse }
        try FileManager.default.removeItem(at: file)
    }
}

@MainActor final class LedgerTransferMutation: ObservableObject {
    @Published private(set) var pending: LedgerTransferWrite?
    @Published private(set) var busy = false
    @Published private(set) var canRetry = false
    @Published private(set) var notice: String?
    @Published private(set) var storageUnavailable = false
    @Published private(set) var unreadableRecord = false
    private let owner: UUID
    private let userID: String?
    private let checkpoint: TransferCheckpoint?

    var locked: Bool { busy || pending != nil || storageUnavailable }

    init(api: APIClient, userID: String?, directory: URL? = nil) {
        owner = api.identity
        self.userID = userID
        // Never associate a legacy login with a mutable display name.
        checkpoint = userID.map { TransferCheckpoint(server: api.baseURL, userID: $0, directory: directory) }
        restore()
    }

    func restore() {
        guard !busy, pending == nil else { return }
        do {
            pending = try checkpoint?.read()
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
        guard owner == api.identity, !busy, unreadableRecord else { return }
        do {
            try checkpoint?.removeUnreadableRecord()
            restore()
            api.notifyLedgerChanged()
        } catch {
            restore()
            if unreadableRecord { notice = "未能清除本机记录，请检查设备存储后重试。" }
        }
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
            // A second window may have started a transfer while the capability read was in flight.
            if let previous = try checkpoint?.read() {
                pending = previous
                return false
            }
            try checkpoint?.save(write)
        } catch {
            notice = "未能保存核对记录，本次转账尚未提交。请检查设备存储后重试。"
            return false
        }
        pending = write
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
        } catch let error as APIError where !retry && error.isDefinitiveWriteRejection &&
            error.code != "FINANCIAL_OPERATION_MISMATCH" {
            if clear(write) {
                notice = error.localizedDescription
                if error.status == 404, write.action.target != nil { api.notifyLedgerChanged() }
            }
            return false
        } catch {
            // An interrupted connection, invalid response or rejected replay cannot
            // disprove a previous commit. Only a read may follow without another tap.
            guard !Task.isCancelled else { return false }
            return await lookup(write, api: api, retry: false)
        }
    }

    func reconcile(api: APIClient, retry: Bool = false) async -> Bool {
        guard owner == api.identity, !busy, let pending, !retry || canRetry else { return false }
        busy = true
        canRetry = false
        notice = nil
        defer { busy = false }
        return await lookup(pending, api: api, retry: retry)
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
                guard write.supportsReplay, try await supportsReplay(api) else {
                    notice = "服务器未确认支持转账重试。请下拉刷新转账列表，核对两个账户的余额。"
                    return false
                }
                try Task.checkCancellation()
                if retry {
                    guard try checkpoint?.read() == write else { throw LedgerDataError.invalidResponse }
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

    private func clear(_ write: LedgerTransferWrite) -> Bool {
        canRetry = false
        do {
            try checkpoint?.remove(write)
            pending = nil
            notice = nil
            return true
        } catch {
            notice = "本机核对记录未能清除，请重新打开转账列表核对。"
            return false
        }
    }

    private func finish(_ write: LedgerTransferWrite, api: APIClient) -> Bool {
        let cleared = clear(write)
        api.notifyLedgerChanged()
        return cleared
    }

    func acknowledgeManualCheck(api: APIClient) {
        guard owner == api.identity, !busy, let pending else { return }
        if clear(pending) { api.notifyLedgerChanged() }
    }
}
