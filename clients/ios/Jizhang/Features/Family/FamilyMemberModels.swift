import Foundation

/// The session checks the outer user, space and grant. The roster must also identify
/// that same grant as the only owner before any member details are displayed.
struct FamilyMemberDirectory: Decodable {
    struct Member: Decodable, Equatable {
        let userId: String
        let grantId: String
        let role: FamilyRole
    }

    struct Invitation: Decodable, Equatable {
        let invitationId: String
        let recipientId: String
        let role: FamilyRole
        let expiresAt: Int64
    }

    struct Transfer: Decodable, Equatable {
        let transferId: String
        let targetGrantId: String
    }

    let members: [Member]
    let invitations: [Invitation]
    let transfer: Transfer?

    func valid(in scope: FamilyScope) -> Bool {
        guard scope.role == .owner, scope.transferId == nil,
              members.filter({ $0.role == .owner }) == [Member(userId: scope.userId,
                                                              grantId: scope.grantId, role: .owner)]
        else { return false }
        var users = Set<String>(), grants = Set<String>(), invites = Set<String>()
        for member in members {
            guard FamilyScope.isID(member.userId), FamilyScope.isID(member.grantId),
                  users.insert(member.userId).inserted, grants.insert(member.grantId).inserted
            else { return false }
        }
        for invitation in invitations {
            guard FamilyScope.isID(invitation.invitationId), FamilyScope.isID(invitation.recipientId),
                  invitation.role != .owner, (1...253_402_300_799_999).contains(invitation.expiresAt),
                  users.insert(invitation.recipientId).inserted, invites.insert(invitation.invitationId).inserted
            else { return false }
        }
        if let transfer {
            return FamilyScope.isID(transfer.transferId) && transfer.targetGrantId != scope.grantId
                && grants.contains(transfer.targetGrantId)
        }
        return true
    }

    func invitationIssue(for id: String) -> String? {
        guard FamilyScope.isID(id) else { return "请填写对方的完整账号编号。" }
        if members.contains(where: { $0.userId == id }) { return "此账号已在当前账本中。" }
        if invitations.contains(where: { $0.recipientId == id }) { return "此账号已有待处理邀请，可下拉刷新核对。" }
        return nil
    }
}

enum FamilyMemberAction {
    case invite(String, FamilyRole)
    case revoke(FamilyMemberDirectory.Invitation)
    case changeRole(FamilyMemberDirectory.Member, FamilyRole)
    case remove(FamilyMemberDirectory.Member)
    case transfer(FamilyMemberDirectory.Member)
    case cancelTransfer(FamilyMemberDirectory.Transfer)
    case acceptTransfer, declineTransfer, leave, archive

    static func recipientId(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    fileprivate func permitted(in scope: FamilyScope, directory: FamilyMemberDirectory?) -> Bool {
        if scope.role != .owner {
            switch self {
            case .acceptTransfer, .declineTransfer: return scope.transferId.map(FamilyScope.isID) == true
            case .leave: return true
            default: return false
            }
        }
        guard let directory, directory.valid(in: scope) else { return false }
        switch self {
        case .invite(let id, let role): return role != .owner && directory.invitationIssue(for: id) == nil
        case .revoke(let invitation): return directory.invitations.contains(invitation)
        case .changeRole(let member, let role):
            return role != .owner && role != member.role && member.role != .owner && directory.members.contains(member)
        case .remove(let member): return member.role != .owner && directory.members.contains(member)
        case .transfer(let member):
            return directory.transfer == nil && member.role != .owner && directory.members.contains(member)
        case .cancelTransfer(let transfer): return directory.transfer == transfer
        case .archive: return directory.members.count == 1
        case .acceptTransfer, .declineTransfer, .leave: return false
        }
    }
}

/// Capture the original target grant and selection generation at confirmation time.
/// Never substitute a freshly read grant for a member who left and joined again.
struct FamilyMemberRequest {
    let action: FamilyMemberAction
    private let scope: FamilyScope
    let operationId = UUID().uuidString.lowercased()

    init?(_ action: FamilyMemberAction, in scope: FamilyScope, directory: FamilyMemberDirectory? = nil) {
        self.scope = scope
        if case .invite(let input, let role) = action {
            self.action = .invite(FamilyMemberAction.recipientId(input), role)
        } else {
            self.action = action
        }
        guard self.action.permitted(in: scope, directory: directory) else { return nil }
    }

    func applies(to current: FamilyScope, directory: FamilyMemberDirectory?) -> Bool {
        scope == current && action.permitted(in: current, directory: directory)
    }

    var returnsToList: Bool {
        switch action {
        case .acceptTransfer, .declineTransfer, .leave, .archive: return true
        default: return false
        }
    }

    var status: Int {
        if case .invite = action { return 201 }
        return 200
    }

    var path: String {
        switch action {
        case .invite: return "/invitations"
        case .revoke(let invitation): return "/invitations/\(invitation.invitationId)/actions"
        case .changeRole(let member, _), .remove(let member), .transfer(let member):
            return "/members/\(member.userId)/actions"
        default: return "/actions"
        }
    }

    var fields: [String: JSONValue] {
        func target(_ member: FamilyMemberDirectory.Member, _ action: String) -> [String: JSONValue] {
            ["memberId": .string(member.userId), "targetGrantId": .string(member.grantId), "action": .string(action)]
        }
        switch action {
        case .invite(let id, let role): return ["recipientId": .string(id), "role": .string(role.rawValue)]
        case .revoke(let invitation):
            return ["invitationId": .string(invitation.invitationId), "action": .string("revoke")]
        case .changeRole(let member, let role):
            var fields = target(member, "role")
            fields["role"] = .string(role.rawValue)
            return fields
        case .remove(let member): return target(member, "remove")
        case .transfer(let member): return target(member, "transfer")
        case .cancelTransfer(let transfer):
            return ["action": .string("cancel-transfer"), "transferId": .string(transfer.transferId)]
        case .acceptTransfer: return ["action": .string("accept-transfer"), "transferId": .string(scope.transferId ?? "")]
        case .declineTransfer: return ["action": .string("decline-transfer"), "transferId": .string(scope.transferId ?? "")]
        case .leave: return ["action": .string("leave")]
        case .archive: return ["action": .string("archive"), "confirm": .bool(true)]
        }
    }

    func accepts(_ response: JSONValue) -> Bool {
        func validID(_ key: String) -> Bool { response[key].stringValue.map(FamilyScope.isID) == true }
        switch action {
        case .invite(_, let role):
            return validID("invitationId") && response["role"] == .string(role.rawValue)
                && (1...253_402_300_799_999).contains(response["expiresAt"].intValue ?? 0)
        case .revoke(let invitation):
            return response["invitationId"] == .string(invitation.invitationId) && response["state"] == .string("revoked")
        case .changeRole(let member, let role):
            return response["memberId"] == .string(member.userId) && response["role"] == .string(role.rawValue)
                && validID("targetGrantId") && response["targetGrantId"] != .string(member.grantId)
                && response["targetGrantId"] != .string(scope.grantId)
        case .remove(let member):
            return response["memberId"] == .string(member.userId) && response["removed"] == .bool(true)
        case .transfer: return validID("transferId")
        case .cancelTransfer(let transfer):
            return response["transferId"] == .string(transfer.transferId) && response["state"] == .string("revoked")
        case .acceptTransfer:
            return response["role"] == .string("owner") && validID("grantId") && response["grantId"] != .string(scope.grantId)
        case .declineTransfer:
            return response["transferId"].stringValue == scope.transferId && response["state"] == .string("declined")
        case .leave: return response["memberId"] == .string(scope.userId) && response["removed"] == .bool(true)
        case .archive: return response["state"] == .string("archived")
        }
    }
}
