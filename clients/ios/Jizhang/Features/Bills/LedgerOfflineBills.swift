import Combine
import CryptoKit
import Foundation

/// Picker versions describe the choices the user actually saw. No balances are cached.
struct LedgerOfflineOptions: Codable {
    struct Account: Codable {
        let id: String
        let name: String
        let type: Int
        let isBuiltin: Bool
        let updatedAt: Int64

        var pickerItem: LedgerAccount {
            LedgerAccount(id: id, name: name, type: type, initialBalanceCents: 0,
                          isBuiltin: isBuiltin, updatedAt: updatedAt)
        }
    }

    let userId: String
    let operationVersion: Int
    let categories: [LedgerCategory]
    let accounts: [Account]
    var transferOperationVersion: Int?
    var editOperationVersion: Int?

    func validate(userID: String) throws {
        guard userId == userID, operationVersion == 1,
              Set(accounts.map(\.id)).count == accounts.count,
              Set(categories.map(\.id)).count == categories.count,
              accounts.allSatisfy({ !$0.id.isEmpty }),
              categories.allSatisfy({ !$0.id.isEmpty && $0.updatedAt != nil }) else {
            throw LedgerDataError.invalidResponse
        }
    }

    func metadata(ordinaryOnly: Bool) -> LedgerMetadata {
        let leaves = LedgerCategory.bookable(in: categories)
        return LedgerMetadata(categories: ordinaryOnly ? leaves.filter(Self.isOrdinary) : leaves,
                              accounts: accounts.map(\.pickerItem))
    }

    static func isOrdinary(_ category: LedgerCategory) -> Bool {
        category.type == LedgerBillKind.expense.rawValue ||
            (category.id != "builtin-income-refund" && category.id != "builtin-income-salary" &&
             category.name.trimmingCharacters(in: .whitespacesAndNewlines) != "工资")
    }

    func request(for draft: LedgerTransactionDraft, id: UUID, original: LedgerTransaction? = nil) throws -> JSONValue {
        guard !draft.isRefund, draft.refundLinkedTxIds.isEmpty else { throw LedgerBillEditError.invalidRefund }
        guard let version = metadata(ordinaryOnly: true).categories.first(where: {
            $0.id == draft.categoryId && $0.type == draft.type.rawValue
        })?.updatedAt else { throw LedgerBillEditError.missingCategory }
        guard let account = accounts.first(where: { $0.id == draft.accountId }) else {
            throw LedgerBillEditError.missingAccount
        }
        if original != nil && editOperationVersion != 1 { throw LedgerOfflineError.upgrade }
        return try LedgerOfflineBill.request(draft, id: id, original: original, userID: userId,
                                             categoryVersion: version, accountVersion: account.updatedAt)
    }
}

enum LedgerOfflineError: LocalizedError {
    case unavailable, changed, invalidTags, noCache, upgrade, missingOriginal, pendingEdit, reviewOnline

    var errorDescription: String? {
        switch self {
        case .unavailable: return "本机记录暂不可用。请解锁设备、检查存储空间后重试。"
        case .changed: return "本机记录已变化，请返回「离线记账」重新打开。"
        case .invalidTags: return "最多添加 20 个标签，每个标签最多 32 个字符。"
        case .noCache: return "尚无可用的分类和账户，请先联网打开一次记账页。"
        case .missingOriginal: return "原账单已删除或不再是普通收支。请联网核对原单或回收站，本机修改不会另记一笔。"
        case .pendingEdit: return "这笔账单已有本机修改，请先到「离线记账」处理。"
        case .reviewOnline: return "请联网读取最新原单，核对后再确认修改。"
        case .upgrade: return "请升级服务端后再同步。本机记录已保留。"
        }
    }
}

/// Delivered with the detail in one server read. Never reconstruct these
/// guards from a refreshed picker or another device's newer bill.
struct LedgerOfflineEdit: Codable {
    let userId: String
    let transactionId: String
    let ordinary: Bool
    let revision: String
    let transactionToken: String
    let fundPurposeRevision: Int64

    func validate(_ bill: LedgerTransaction, userID: String) throws {
        guard userId == userID, !transactionId.isEmpty, transactionId == bill.id,
              !transactionToken.isEmpty, !revision.isEmpty, fundPurposeRevision >= 0,
              fundPurposeRevision == bill.fundPurposeRevision else {
            throw LedgerDataError.invalidResponse
        }
        if ordinary {
            guard !bill.isRefund, (bill.refundLinkedTxIds ?? []).isEmpty,
                  !["builtin-income-salary", "builtin-income-refund"].contains(bill.categoryId) else {
                throw LedgerDataError.invalidResponse
            }
        }
    }

    func facts(for bill: LedgerTransaction) -> LedgerBillPurposeSnapshot.Facts {
        .init(transactionId: transactionId, transactionToken: transactionToken,
              fundPurposeRevision: fundPurposeRevision, fundPurpose: bill.fundPurpose)
    }
}

extension LedgerTransaction {
    /// Keep only the original bill. A related refund's note belongs to another detail.
    var offlineCopy: Self {
        var copy = self
        copy.refundDetails = nil
        return copy
    }

    func editVersion(userID: String) throws -> LedgerOfflineEdit {
        guard let offlineEdit else { throw LedgerOfflineError.upgrade }
        try offlineEdit.validate(self, userID: userID)
        return offlineEdit
    }
}

struct LedgerOfflineBill: Codable, Identifiable {
    enum Status: String, Codable {
        case draft, queued, uncertain, failed, posted

        var editable: Bool { self == .draft || self == .failed }
        var title: String {
            switch self {
            case .draft: return "草稿"
            case .queued: return "待同步"
            case .uncertain: return "结果未明"
            case .failed: return "同步失败"
            case .posted: return "已入账"
            }
        }
    }

    let id: UUID
    let draft: LedgerTransactionDraft
    let categoryName: String
    let accountName: String
    let request: JSONValue?
    var status: Status
    var message: String?
    // Known from the start for edits and only after posting for creates.
    // A missing original must not turn a damaged edit draft into a new bill.
    var transactionId: String?

    // Absent on old files and creates.
    var original: LedgerTransaction?
    var categoryVersion: Int64?
    var accountVersion: Int64?

    var method: String { original == nil ? "POST" : "PATCH" }
    var path: String { "/offline/transactions" + (original.map { "/" + LedgerURL.segment($0.id) } ?? "") }
    var successStatus: Int { original == nil ? 201 : 200 }

    static func request(_ draft: LedgerTransactionDraft, id: UUID, original: LedgerTransaction?,
                        userID: String, categoryVersion: Int64, accountVersion: Int64) throws -> JSONValue {
        let version = try original?.editVersion(userID: userID)
        if version?.ordinary == false { throw LedgerOfflineError.missingOriginal }
        let facts = original.flatMap { version?.facts(for: $0) }
        guard case .object(var fields) = try draft.body(operationId: id.uuidString.lowercased(), snapshot: facts)
        else { throw LedgerDataError.invalidResponse }
        var tags = draft.tagNames
        if let original, let version {
            fields["expectedUpdatedAt"] = .integer(original.updatedAt)
            fields["expectedEditRevision"] = .string(version.revision)
            if draft.tags == original.tags.joined(separator: "，") {
                tags = original.tags
                fields["tags"] = .array(tags.map(JSONValue.string))
            }
        }
        try LedgerTransactionDraft.validateTags(tags)
        fields["expectedUserId"] = .string(userID)
        fields["expectedCategoryUpdatedAt"] = .integer(categoryVersion)
        fields["expectedAccountUpdatedAt"] = .integer(accountVersion)
        return .object(fields)
    }

    func validate(userID: String) throws {
        guard !draft.isRefund, draft.refundLinkedTxIds.isEmpty,
              (status == .draft) == (request == nil),
              (original != nil || status == .posted) == (transactionId != nil) else { throw LedgerOfflineError.changed }
        if let original {
            guard try original.editVersion(userID: userID).ordinary,
                  transactionId == original.id else { throw LedgerOfflineError.changed }
        }
        if let request {
            guard let category = categoryVersion ?? request["expectedCategoryUpdatedAt"].intValue,
                  let account = accountVersion ?? request["expectedAccountUpdatedAt"].intValue,
                  try Self.request(draft, id: id, original: original, userID: userID,
                                   categoryVersion: category, accountVersion: account) == request
            else { throw LedgerOfflineError.changed }
        }
    }

    func validatedResult(_ value: JSONValue) throws -> String {
        let row: LedgerTransaction = try value.decode()
        guard let request, !row.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !row.isRefund, (row.refundLinkedTxIds ?? []).isEmpty,
              ["amountCents", "date", "accountId", "categoryId", "note", "tags", "type", "isRefund", "fundPurpose"]
                .allSatisfy({ value[$0] == request[$0] }) else { throw LedgerDataError.invalidResponse }
        if let original {
            guard row.id == original.id, row.updatedAt > original.updatedAt,
                  let revision = row.fundPurposeRevision, let previous = original.fundPurposeRevision,
                  revision >= previous, row.fundPurpose == original.fundPurpose || revision > previous,
                  value.objectValue?["fundPurpose"] != nil else { throw LedgerDataError.invalidResponse }
        }
        return row.id
    }

    func validatedReceipt(_ value: JSONValue) throws -> String {
        guard value["operationId"].stringValue?.lowercased() == id.uuidString.lowercased(),
              value["method"] == .string(method),
              value["resource"] == .string("/api/v1/offline/transactions" + (original.map { "/" + $0.id } ?? "")),
              value["statusCode"] == .integer(Int64(successStatus)) else { throw LedgerDataError.invalidResponse }
        return try validatedResult(value["response"])
    }
}

/// One instance per APIClient, shared by all editing sheets and windows.
/// Never publish a state transition before its atomic replacement succeeds.
/// Read-only projection of the two local journals. Never include amounts, recent history
/// or a second copy of an operation that moved from a draft into the pending slot.
struct LedgerPendingSummary: Equatable {
    private(set) var drafts = 0
    private(set) var queued = 0
    private(set) var review = 0

    init(bills: [LedgerOfflineBill.Status]) {
        for status in bills {
            switch status {
            case .draft: drafts += 1
            case .queued: queued += 1
            case .uncertain, .failed: review += 1
            case .posted: break
            }
        }
    }

    init(transfers: [LedgerLocalTransfer.Status], pendingQueued: Bool?) {
        for status in transfers {
            switch status {
            case .draft: drafts += 1
            case .failed: review += 1
            case .posted: break
            }
        }
        if let pendingQueued {
            if pendingQueued { queued += 1 } else { review += 1 }
        }
    }

    var detail: String? {
        var parts = [String]()
        if review > 0 { parts.append("需核对 \(review) 笔") }
        if queued > 0 { parts.append("待同步 \(queued) 笔") }
        if drafts > 0 { parts.append("本机草稿 \(drafts) 笔") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

@MainActor final class LedgerOfflineBills: ObservableObject {
    private struct Snapshot: Codable {
        let scope: String
        var options: LedgerOfflineOptions?
        var items: [LedgerOfflineBill] = []
        var recent: [LedgerTransaction]?
    }

    // A damaged template library must never block receipt recovery or be
    // rewritten by a background refresh of the account/category cache.
    private struct TemplateLibrary: Codable {
        let scope: String
        let templates: [LedgerBillTemplate]
    }

    private var templateFile: URL { file.deletingPathExtension().appendingPathExtension("templates.json") }
    @Published private(set) var templates: [LedgerBillTemplate] = []

    let transfers: LedgerTransferMutation
    private let owner: UUID
    private let userID: String
    private let file: URL
    private var active = true
    private var optionsRevision = 0
    @Published private var snapshot: Snapshot
    @Published private(set) var storageUnavailable = false
    @Published private(set) var syncing = false
    @Published private(set) var sending = Set<UUID>()
    @Published private(set) var notice: String?

    var items: [LedgerOfflineBill] { snapshot.items }
    var recent: [LedgerTransaction] { snapshot.recent ?? [] }
    var picker: LedgerMetadata { snapshot.options?.metadata(ordinaryOnly: true) ?? .empty }
    var outstanding: Int { items.filter { $0.status != .posted }.count }

    func homePending(api: APIClient) -> (bills: String?, transfers: String?) {
        guard current(api) else { return (nil, nil) }
        let unavailable = "本机记录暂时无法读取，需核对"
        let billDetail = storageUnavailable ? unavailable : LedgerPendingSummary(bills: items.map(\.status)).detail
        let transferDetail = transfers.storageUnavailable ? unavailable : LedgerPendingSummary(
            transfers: transfers.entries.map(\.status), pendingQueued: transfers.pending?.queued
        ).detail
        return (billDetail, transferDetail)
    }

    init(api: APIClient, userID: String, directory: URL? = nil) {
        transfers = LedgerTransferMutation(api: api, userID: userID,
            directory: directory?.appendingPathComponent("Transfers", isDirectory: true))
        self.owner = api.identity
        self.userID = userID
        let scope = SHA256.hash(data: Data((api.baseURL.absoluteString + "\n" + userID).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jizhang/OfflineBills", isDirectory: true)
        file = root.appendingPathComponent(scope + ".json")
        snapshot = Snapshot(scope: scope)
        restore()
    }

    func deactivate() {
        active = false
        transfers.deactivate()
        snapshot = Snapshot(scope: snapshot.scope)
        templates = []
        notice = nil
    }

    func current(_ api: APIClient) -> Bool {
        active && owner == api.identity && api.offlineBills === self && api.hasSession
    }

    // One protected file per kind of online confirmation. The offline
    // synchronizer never posts these, including after a restart.
    func loanCheckpoint(api: APIClient, for user: String) throws -> LedgerLoanWrite? {
        try onlineCheckpoint(LedgerLoanWrite.self, api: api, for: user)
    }

    func onlineCheckpoint<Write: LedgerOnlineWrite>(_ type: Write.Type, api: APIClient, for user: String) throws -> Write? {
        guard current(api), userID == user else { throw LedgerOfflineError.unavailable }
        let url = file.deletingPathExtension().appendingPathExtension(Write.checkpointName)
        do {
            let write = try JSONDecoder().decode(type, from: Data(contentsOf: url))
            guard write.body["expectedUserId"] == .string(userID),
                  write.body["operationId"] == .string(write.operationID) else { throw LedgerOfflineError.unavailable }
            return write
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func replaceOnlineCheckpoint<Write: LedgerOnlineWrite>(_ old: Write?, with next: Write?, api: APIClient, for user: String) throws {
        guard try onlineCheckpoint(Write.self, api: api, for: user) == old else { throw LedgerOfflineError.unavailable }
        let url = file.deletingPathExtension().appendingPathExtension(Write.checkpointName)
        if let next {
            guard next.body["expectedUserId"] == .string(userID),
                  next.body["operationId"] == .string(next.operationID) else { throw LedgerOfflineError.unavailable }
            try writeProtected(next, to: url)
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }

    func loadTemplates(api: APIClient) throws {
        guard current(api) else { throw LedgerTemplateError.changed }
        do {
            let saved = try JSONDecoder().decode(TemplateLibrary.self, from: Data(contentsOf: templateFile))
            guard saved.scope == snapshot.scope,
                  Set(saved.templates.map(\.id)).count == saved.templates.count else { throw LedgerTemplateError.changed }
            for item in saved.templates { try item.validate() }
            templates = saved.templates
        } catch CocoaError.fileReadNoSuchFile {
            templates = []
        } catch {
            templates = []
            throw LedgerTemplateError.unavailable
        }
    }

    func changeTemplate(_ previous: LedgerBillTemplate?, to updated: LedgerBillTemplate?, api: APIClient) throws {
        try loadTemplates(api: api)
        var next = templates
        if let previous {
            guard let index = next.firstIndex(of: previous) else { throw LedgerTemplateError.changed }
            next.remove(at: index)
        }
        if let updated {
            try updated.validate()
            guard !next.contains(where: { $0.name == updated.name || $0.id == updated.id }) else {
                throw LedgerTemplateError.duplicateName
            }
            next.insert(updated, at: 0)
        }
        do {
            try writeProtected(TemplateLibrary(scope: snapshot.scope, templates: next), to: templateFile)
            templates = next
        } catch {
            throw LedgerTemplateError.unavailable
        }
    }

    private func restore() {
        guard active else { return }
        do {
            let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            guard saved.scope == snapshot.scope, Set(saved.items.map(\.id)).count == saved.items.count else {
                throw LedgerOfflineError.changed
            }
            try saved.options?.validate(userID: userID)
            for item in saved.items { try item.validate(userID: userID) }
            for bill in saved.recent ?? [] {
                guard try bill.editVersion(userID: userID).ordinary else { throw LedgerOfflineError.changed }
            }
            snapshot = saved
            storageUnavailable = false
        } catch CocoaError.fileReadNoSuchFile {
            storageUnavailable = !items.isEmpty
        } catch {
            storageUnavailable = true
        }
    }

    private func writeProtected(_ value: some Encodable, to destination: URL) throws {
        var root = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try root.setResourceValues(flags)
        try JSONEncoder().encode(value).write(to: destination, options: [.atomic, .completeFileProtection])
    }

    private func persist(_ next: Snapshot) throws {
        guard active, !storageUnavailable else { throw LedgerOfflineError.unavailable }
        do {
            try writeProtected(next, to: file)
            snapshot = next
        } catch {
            storageUnavailable = true
            throw LedgerOfflineError.unavailable
        }
    }

    func options(api: APIClient) async throws -> (values: LedgerOfflineOptions, cached: Bool) {
        guard current(api) else { throw CancellationError() }
        if storageUnavailable { restore() }
        guard !storageUnavailable else { throw LedgerOfflineError.unavailable }
        optionsRevision += 1
        let ticket = optionsRevision
        do {
            let values: LedgerOfflineOptions = try await api.request("/offline/bill-options", expectedStatus: 200)
            guard current(api), !Task.isCancelled else { throw CancellationError() }
            try values.validate(userID: userID)
            if ticket == optionsRevision {
                var next = snapshot
                next.options = values
                try persist(next)
            }
            return (values, false)
        } catch let failure as APIError where ["OFFLINE", "TIMEOUT", "CONNECTION_FAILED"].contains(failure.code) {
            guard current(api), !Task.isCancelled else { throw CancellationError() }
            guard let cached = snapshot.options else { throw LedgerOfflineError.noCache }
            return (cached, true)
        }
    }

    func hasEdit(_ transactionID: String, except localID: UUID? = nil) -> Bool {
        items.contains { $0.original?.id == transactionID && $0.id != localID && $0.status != .posted }
    }

    /// A storage failure already sets storageUnavailable. Keep the online
    /// detail readable even when the protected file cannot be updated.
    func cacheViewedBill(_ bill: LedgerTransaction, api: APIClient) throws {
        do { try rememberDetail(bill, api: api) }
        catch LedgerOfflineError.unavailable { notice = LedgerOfflineError.unavailable.localizedDescription }
    }

    func rememberDetail(_ bill: LedgerTransaction, api: APIClient) throws {
        guard current(api) else { throw CancellationError() }
        guard bill.offlineEdit != nil else { return }
        let version = try bill.editVersion(userID: userID)
        var list = recent.filter { $0.id != bill.id }
        if version.ordinary { list.insert(bill.offlineCopy, at: 0) }
        var next = snapshot
        next.recent = Array(list.prefix(20))
        try persist(next)
    }

    func forgetDetail(_ id: String, api: APIClient) {
        guard current(api), recent.contains(where: { $0.id == id }) else { return }
        var next = snapshot
        next.recent?.removeAll { $0.id == id }
        do { try persist(next) }
        catch { notice = error.localizedDescription }
    }

    /// A new local ID also fences stale editors. Only explicit confirmation
    /// creates a frozen request that the network recovery loop can send.
    func store(_ draft: LedgerTransactionDraft, replacing prior: UUID?, options: LedgerOfflineOptions,
               confirmed: Bool, api: APIClient, original: LedgerTransaction? = nil) throws -> LedgerOfflineBill {
        try options.validate(userID: userID)
        guard current(api), !draft.isRefund, draft.refundLinkedTxIds.isEmpty else {
            throw LedgerOfflineError.changed
        }
        if let original {
            guard options.editOperationVersion == 1 else { throw LedgerOfflineError.upgrade }
            guard try original.editVersion(userID: userID).ordinary else { throw LedgerOfflineError.missingOriginal }
            guard !hasEdit(original.id, except: prior) else { throw LedgerOfflineError.pendingEdit }
        }
        var next = snapshot
        if let prior {
            guard let index = items.firstIndex(where: { $0.id == prior && $0.status.editable }),
                  items[index].original?.id == original?.id else {
                throw LedgerOfflineError.changed
            }
            next.items.remove(at: index)
        }
        let id = UUID()
        let meta = options.metadata(ordinaryOnly: true)
        let item = LedgerOfflineBill(id: id, draft: draft, categoryName: meta.categoryName(draft.categoryId),
            accountName: meta.accountName(draft.accountId),
            request: confirmed ? try options.request(for: draft, id: id, original: original) : nil,
            status: confirmed ? .queued : .draft, transactionId: original?.id, original: original?.offlineCopy,
            categoryVersion: meta.categories.first { $0.id == draft.categoryId }?.updatedAt,
            accountVersion: meta.accounts.first { $0.id == draft.accountId }?.updatedAt)
        next.items.insert(item, at: 0)
        try persist(next)
        return item
    }

    func remove(_ id: UUID, api: APIClient) throws {
        guard current(api), !sending.contains(id),
              let item = items.first(where: { $0.id == id }), item.status != .uncertain else {
            throw LedgerOfflineError.changed
        }
        var next = snapshot
        next.items.removeAll { $0.id == id }
        try persist(next)
    }

    private func update(_ item: LedgerOfflineBill, status: LedgerOfflineBill.Status,
                        message: String? = nil, transactionId: String? = nil) throws {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { throw LedgerOfflineError.changed }
        var next = snapshot
        next.items[index].status = status
        next.items[index].message = message
        next.items[index].transactionId = transactionId ?? item.original?.id
        if status == .posted {
            if let original = item.original {
                next.recent?.removeAll { $0.id == original.id && $0.offlineEdit?.revision == original.offlineEdit?.revision }
            }
            var completed = 0
            next.items.removeAll { row in
                guard row.status == .posted else { return false }
                completed += 1
                return completed > 20
            }
        }
        try persist(next)
    }

    /// Only never-sent confirmations can write automatically. Interrupted
    /// submissions get a read-only lookup first, even for a manual retry.
    func resume(api: APIClient, retryID: UUID? = nil) async {
        guard current(api), !syncing else { return }
        if let retryID {
            guard !sending.contains(retryID), items.contains(where: { $0.id == retryID && $0.status == .uncertain })
            else { return }
        }
        syncing = true
        notice = nil
        defer { syncing = false }
        do {
            let result = try await options(api: api)
            guard !result.cached else {
                notice = "当前离线，已确认的账单会在联网后同步。"
                return
            }
            if let retryID {
                await send(retryID, api: api, options: result.values, retry: true)
                return
            }
            await transfers.resume(api: api, options: result.values)
            for row in items.reversed() where row.status == .queued || row.status == .uncertain {
                guard current(api), !Task.isCancelled, !storageUnavailable else { break }
                await send(row.id, api: api, options: result.values)
            }
        } catch {
            guard current(api), !Task.isCancelled else { return }
            notice = (error as? APIError)?.status == 404 ? LedgerOfflineError.upgrade.localizedDescription : error.localizedDescription
        }
    }

    func send(_ id: UUID, api: APIClient, options: LedgerOfflineOptions, retry: Bool = false) async {
        guard current(api), options.userId == userID, !storageUnavailable, !Task.isCancelled, !sending.contains(id),
              let row = items.first(where: { $0.id == id }), let request = row.request,
              row.status == .queued || row.status == .uncertain else { return }
        sending.insert(id)
        defer { sending.remove(id) }
        do {
            if row.status == .uncertain {
                do {
                    let value: JSONValue = try await api.request("/financial-planning/operations/" + id.uuidString.lowercased(),
                                                                  expectedStatus: 200)
                    guard current(api), !Task.isCancelled else { return }
                    try update(row, status: .posted, transactionId: row.validatedReceipt(value))
                    api.notifyLedgerChanged()
                    return
                } catch let failure as APIError where failure.status == 404 {
                    guard retry else { return }
                }
            }
            guard current(api), !Task.isCancelled else { return }
            if row.original != nil && (options.editOperationVersion != 1 || snapshot.options?.editOperationVersion != 1) {
                notice = LedgerOfflineError.upgrade.localizedDescription
                return
            }
            // If the process dies from here on, even before URLSession starts,
            // the only automatic action permitted at startup is a receipt lookup.
            try update(row, status: .uncertain)
            let value: JSONValue
            do {
                value = try await api.request(row.path, method: row.method, body: request, expectedStatus: row.successStatus)
            } catch let failure as APIError where
                (failure.status == 409 && (failure.code == "FINANCIAL_REVISION_CONFLICT" ||
                    (row.original != nil && failure.code == "FINANCIAL_SOURCE_CHANGED"))) ||
                (failure.status == 400 && ["VALIDATION", "FINANCIAL_INVALID"].contains(failure.code)) {
                guard current(api) else { return }
                // These domain checks run inside the server transaction after replay lookup.
                let reason: String
                if failure.code == "FINANCIAL_SOURCE_CHANGED" {
                    reason = "原账单已变动或删除。修改已保留，请联网对照原单后再确认。"
                } else {
                    reason = failure.status == 409 ? "账户或分类已变化，请重新核对后确认。" : "请检查金额、日期、账户和分类后再确认。"
                }
                try update(row, status: .failed, message: reason)
                return
            }
            guard current(api), !Task.isCancelled else { return }
            try update(row, status: .posted, transactionId: row.validatedResult(value))
            api.notifyLedgerChanged()
        } catch {
            guard current(api), !Task.isCancelled else { return }
            notice = storageUnavailable ? LedgerOfflineError.unavailable.localizedDescription
                : "提交结果尚未确认，请在离线记账中核对原提交。"
        }
    }
}
