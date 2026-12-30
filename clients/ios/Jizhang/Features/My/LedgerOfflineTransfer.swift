import Foundation

/// Versions belong to the choices shown in the editor. Refreshing the picker
/// must never update a request that has already been confirmed.
struct LedgerTransferReferences: Codable, Equatable {
    let userID: String
    let fromVersion: Int64
    let toVersion: Int64
    var queued: Bool
}

struct LedgerLocalTransfer: Codable, Identifiable, Equatable {
    enum Status: String, Codable {
        case draft, failed, posted

        var title: String {
            switch self {
            case .draft: return "草稿"
            case .failed: return "同步失败"
            case .posted: return "已入账"
            }
        }
    }

    let id: UUID
    let status: Status
    let draft: LedgerTransferDraft
    let accountNames: String
    let fromVersion: Int64?
    let toVersion: Int64?
}

/// An editable draft and its confirmation change places in one atomic save.
/// The single pending slot also covers the original online create/edit/delete.
struct LedgerTransferJournal: Codable, Equatable {
    let scope: String
    var pending: LedgerTransferWrite?
    var entries: [LedgerLocalTransfer] = []

    mutating func removeEditable(_ id: UUID?) throws {
        guard let id else { return }
        guard let index = entries.firstIndex(where: { $0.id == id && $0.status != .posted }) else {
            throw LedgerOfflineError.changed
        }
        entries.remove(at: index)
    }

    mutating func resolve(_ write: LedgerTransferWrite, as status: LedgerLocalTransfer.Status?) {
        pending = nil
        guard let status, let versions = write.offline else { return }
        entries.insert(LedgerLocalTransfer(id: write.id, status: status, draft: LedgerTransferDraft(write.fields),
            accountNames: write.accountNames, fromVersion: versions.fromVersion, toVersion: versions.toVersion), at: 0)
        var posted = 0
        entries.removeAll {
            guard $0.status == .posted else { return false }
            posted += 1
            return posted > 20
        }
    }
}
