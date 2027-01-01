import Foundation

enum FamilyRole: String, Codable, Sendable {
    case owner, editor, viewer

    var title: String {
        switch self {
        case .owner: return "所有者"
        case .editor: return "记账成员"
        case .viewer: return "只读成员"
        }
    }
}

/// A selection is local to one authenticated APIClient. Even selecting the same grant twice
/// creates different scopes. The server still checks membership on every request.
struct FamilyScope: Equatable, Sendable {
    let userId: String
    let spaceId: String
    let grantId: String
    let name: String
    let role: FamilyRole
    let transferId: String?
    let generation: UUID

    init(userId: String, spaceId: String, grantId: String, name: String, role: FamilyRole,
         transferId: String? = nil, generation: UUID = UUID()) {
        self.userId = userId
        self.spaceId = spaceId
        self.grantId = grantId
        self.name = name
        self.role = role
        self.transferId = transferId
        self.generation = generation
    }

    static func isID(_ value: String) -> Bool {
        guard value.utf8.count == 36, let uuid = UUID(uuidString: value),
              uuid.uuidString.lowercased() == value else { return false }
        return uuid.uuid.6 >> 4 == 4 && uuid.uuid.8 >> 6 == 2
    }

    // An audited export may have been requested by another client using a different UUID version.
    static func isOperationID(_ value: String) -> Bool {
        value.utf8.count == 36 && UUID(uuidString: value)?.uuidString.lowercased() == value
    }

    static func validName(_ value: String) -> Bool {
        !value.isEmpty && value.utf16.count <= 64 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && !value.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

struct FamilyDirectory: Decodable, Equatable {
    struct Space: Decodable, Equatable, Identifiable {
        let spaceId: String
        let grantId: String
        let name: String
        let role: FamilyRole
        let transferId: String?
        var id: String { spaceId }

        func scope(for userId: String, generation: UUID) -> FamilyScope {
            FamilyScope(userId: userId, spaceId: spaceId, grantId: grantId, name: name,
                        role: role, transferId: transferId, generation: generation)
        }
    }

    struct Invitation: Decodable, Equatable, Identifiable {
        let invitationId: String
        let spaceId: String
        let name: String
        let role: FamilyRole
        let expiresAt: Int64
        var id: String { invitationId }
        var isExpired: Bool { expiresAt <= Int64(Date().timeIntervalSince1970 * 1000) }
    }

    let userId: String
    let spaces: [Space]
    let invitations: [Invitation]

    func validated(for expected: String) throws -> FamilyDirectory {
        var ids = Set<String>()
        var grants = Set<String>()
        var invites = Set<String>()
        guard userId == expected, !expected.isEmpty else { throw APIError.invalidResponse }
        for space in spaces {
            guard FamilyScope.isID(space.spaceId), FamilyScope.isID(space.grantId),
                  FamilyScope.validName(space.name), ids.insert(space.spaceId).inserted,
                  grants.insert(space.grantId).inserted else { throw APIError.invalidResponse }
            if let transfer = space.transferId {
                guard space.role != .owner, FamilyScope.isID(transfer) else { throw APIError.invalidResponse }
            }
        }
        for invitation in invitations {
            guard FamilyScope.isID(invitation.invitationId), FamilyScope.isID(invitation.spaceId),
                  ids.insert(invitation.spaceId).inserted, invites.insert(invitation.invitationId).inserted,
                  FamilyScope.validName(invitation.name), invitation.role != .owner,
                  (1...9_007_199_254_740_991).contains(invitation.expiresAt) else { throw APIError.invalidResponse }
        }
        return self
    }
}

struct FamilyDownload: Sendable {
    let data: Data
    let mimeType: String
    let headers: [String: String]

    func decode<T: Decodable>(_ type: T.Type = T.self) throws -> T {
        guard mimeType == "application/json" else { throw APIError.invalidResponse }
        return try JSONDecoder().decode(type, from: data)
    }
}
