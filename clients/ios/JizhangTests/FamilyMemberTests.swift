import Foundation
import XCTest
@testable import Jizhang

class FamilyMemberTestCase: XCTestCase {
    let owner = "10000000-0000-4000-8000-000000000001"
    let member = "20000000-0000-4000-8000-000000000002"
    let recipient = "30000000-0000-4000-8000-000000000003"
    let newcomer = "aaaaaaaa-0000-4000-8000-000000000004"
    let ownerGrant = "40000000-0000-4000-8000-000000000001"
    let memberGrant = "50000000-0000-4000-8000-000000000002"
    let newGrant = "60000000-0000-4000-8000-000000000003"
    let invitation = "70000000-0000-4000-8000-000000000001"
    let transfer = "80000000-0000-4000-8000-000000000001"
    let space = "90000000-0000-4000-8000-000000000001"

    func scope(_ role: FamilyRole = .owner, transferId: String? = nil) -> FamilyScope {
        FamilyScope(userId: role == .owner ? owner : member, spaceId: space,
                    grantId: role == .owner ? ownerGrant : memberGrant,
                    name: "三代同堂的家庭生活与旅行开支", role: role, transferId: transferId)
    }

    func roster(transferring: Bool = false) throws -> FamilyMemberDirectory {
        let proposal = transferring ? """
        {"transferId":"\(transfer)","targetGrantId":"\(memberGrant)"}
        """ : "null"
        let json = """
        {"userId":"\(owner)","spaceId":"\(space)","grantId":"\(ownerGrant)",
         "members":[{"userId":"\(owner)","role":"owner","grantId":"\(ownerGrant)"},
                    {"userId":"\(member)","role":"viewer","grantId":"\(memberGrant)"}],
         "invitations":[{"invitationId":"\(invitation)","recipientId":"\(recipient)",
                         "role":"editor","expiresAt":1956787200000}],"transfer":\(proposal)}
        """
        return try JSONDecoder().decode(FamilyMemberDirectory.self, from: Data(json.utf8))
    }
}

final class FamilyMemberTests: FamilyMemberTestCase {
    func testOnlyMatchingSoleOwnerCanSeeAConsistentRoster() throws {
        let page = try roster(transferring: true)
        let me = scope()
        XCTAssertTrue(page.valid(in: me))
        XCTAssertFalse(page.valid(in: scope(.viewer)))
        XCTAssertFalse(page.valid(in: scope(.editor)))
        let replacement = FamilyScope(userId: owner, spaceId: space, grantId: newGrant, name: me.name, role: .owner)
        XCTAssertFalse(page.valid(in: replacement))
        XCTAssertFalse(FamilyMemberDirectory(members: page.members + [page.members[1]],
                                           invitations: [], transfer: nil).valid(in: me))
        for badMember in [FamilyMemberDirectory.Member(userId: member, grantId: memberGrant, role: .owner),
                          .init(userId: member, grantId: ownerGrant, role: .viewer),
                          .init(userId: "../actions", grantId: memberGrant, role: .editor)] {
            XCTAssertFalse(FamilyMemberDirectory(members: [page.members[0], badMember],
                                                invitations: [], transfer: nil).valid(in: me))
        }
        XCTAssertFalse(FamilyMemberDirectory(members: [page.members[0]], invitations: [],
                                            transfer: page.transfer).valid(in: me))
        XCTAssertFalse(FamilyMemberDirectory(members: page.members, invitations: page.invitations + page.invitations,
                                            transfer: nil).valid(in: me))
        let invalid = FamilyMemberDirectory.Invitation(invitationId: invitation, recipientId: recipient,
                                                       role: .owner, expiresAt: 1_956_787_200_000)
        XCTAssertFalse(FamilyMemberDirectory(members: page.members, invitations: [invalid], transfer: nil).valid(in: me))
    }

    func testInviteIsDirectedAndOnlyPendingInvitationCanBeRevoked() throws {
        let me = scope()
        let page = try roster()
        for invalid in [owner, member, recipient, "", "账号名", "00000000-0000-0000-0000-000000000000"] {
            XCTAssertNil(FamilyMemberRequest(.invite(invalid, .viewer), in: me, directory: page))
        }
        XCTAssertNil(FamilyMemberRequest(.invite(newcomer, .owner), in: me, directory: page))
        let request = try XCTUnwrap(FamilyMemberRequest(.invite(" " + newcomer.uppercased() + "\n", .viewer),
                                                         in: me, directory: page))
        XCTAssertEqual(request.path, "/invitations")
        XCTAssertEqual(request.status, 201)
        XCTAssertEqual(request.fields, ["recipientId": .string(newcomer), "role": .string("viewer")])
        XCTAssertTrue(request.accepts(.object(["invitationId": .string(newGrant), "role": .string("viewer"),
                                               "expiresAt": .integer(1_956_787_200_000)])))
        XCTAssertFalse(request.accepts(.object(["invitationId": .string(newGrant), "role": .string("editor"),
                                                "expiresAt": .integer(1_956_787_200_000)])))
        let revoke = try XCTUnwrap(FamilyMemberRequest(.revoke(page.invitations[0]), in: me, directory: page))
        XCTAssertEqual(revoke.path, "/invitations/\(invitation)/actions")
        XCTAssertEqual(revoke.fields, ["invitationId": .string(invitation), "action": .string("revoke")])
        XCTAssertTrue(revoke.accepts(.object(["invitationId": .string(invitation), "state": .string("revoked")])))
        XCTAssertFalse(revoke.accepts(.object(["invitationId": .string(invitation), "state": .string("accepted")])))
        XCTAssertFalse(revoke.applies(to: me, directory: .init(members: page.members, invitations: [], transfer: nil)))
    }

    func testRoleAndRemovalBindOriginalMemberGrantAndPageGeneration() throws {
        let me = scope()
        let page = try roster()
        let target = page.members[1]
        let change = try XCTUnwrap(FamilyMemberRequest(.changeRole(target, .editor), in: me, directory: page))
        XCTAssertEqual(change.path, "/members/\(member)/actions")
        XCTAssertEqual(change.fields, ["memberId": .string(member), "targetGrantId": .string(memberGrant),
                                       "action": .string("role"), "role": .string("editor")])
        XCTAssertFalse(change.accepts(.object(["memberId": .string(member), "targetGrantId": .string(memberGrant),
                                               "role": .string("editor")])))
        XCTAssertFalse(change.accepts(.object(["memberId": .string(member), "targetGrantId": .string(ownerGrant),
                                               "role": .string("editor")])))
        XCTAssertTrue(change.accepts(.object(["memberId": .string(member), "targetGrantId": .string(newGrant),
                                              "role": .string("editor")])))
        XCTAssertNil(FamilyMemberRequest(.changeRole(target, .owner), in: me, directory: page))
        XCTAssertNil(FamilyMemberRequest(.changeRole(target, .viewer), in: me, directory: page))
        XCTAssertNil(FamilyMemberRequest(.remove(page.members[0]), in: me, directory: page))
        XCTAssertNil(FamilyMemberRequest(.remove(target), in: scope(.editor), directory: page))
        let remove = try XCTUnwrap(FamilyMemberRequest(.remove(target), in: me, directory: page))
        XCTAssertEqual(remove.fields, ["memberId": .string(member), "targetGrantId": .string(memberGrant),
                                       "action": .string("remove")])
        XCTAssertTrue(remove.accepts(.object(["memberId": .string(member), "removed": .bool(true)])))
        XCTAssertFalse(remove.accepts(.object(["memberId": .string(owner), "removed": .bool(true)])))
        XCTAssertNotEqual(change.operationId, remove.operationId)
        XCTAssertTrue(FamilyScope.isID(remove.operationId))
        let rejoined = FamilyMemberDirectory(members: [page.members[0], .init(userId: member, grantId: newGrant,
                                                                              role: .viewer)],
                                             invitations: [], transfer: nil)
        for request in [change, remove] {
            XCTAssertTrue(request.applies(to: me, directory: page))
            XCTAssertFalse(request.applies(to: scope(), directory: page))
            XCTAssertFalse(request.applies(to: me, directory: rejoined))
        }
    }

    func testOnlyOwnerCanStartAndCancelASingleTransfer() throws {
        let me = scope()
        let page = try roster()
        let pending = try roster(transferring: true)
        let request = try XCTUnwrap(FamilyMemberRequest(.transfer(page.members[1]), in: me, directory: page))
        XCTAssertEqual(request.fields, ["memberId": .string(member), "targetGrantId": .string(memberGrant),
                                        "action": .string("transfer")])
        XCTAssertTrue(request.accepts(.object(["transferId": .string(transfer)])))
        XCTAssertFalse(request.applies(to: me, directory: pending))
        XCTAssertNil(FamilyMemberRequest(.transfer(page.members[0]), in: me, directory: page))
        let proposal = try XCTUnwrap(pending.transfer)
        let cancel = try XCTUnwrap(FamilyMemberRequest(.cancelTransfer(proposal), in: me, directory: pending))
        XCTAssertEqual(cancel.path, "/actions")
        XCTAssertEqual(cancel.fields, ["transferId": .string(transfer), "action": .string("cancel-transfer")])
        XCTAssertTrue(cancel.accepts(.object(["transferId": .string(transfer), "state": .string("revoked")])))
        XCTAssertFalse(cancel.applies(to: me, directory: page))
        XCTAssertNil(FamilyMemberRequest(.cancelTransfer(proposal), in: scope(.viewer, transferId: transfer)))
    }

    func testOnlyDesignatedNonOwnerCanRespondToTransferAndLeave() throws {
        XCTAssertNil(FamilyMemberRequest(.acceptTransfer, in: scope(.viewer)))
        XCTAssertNil(FamilyMemberRequest(.declineTransfer, in: scope(.editor)))
        XCTAssertNil(FamilyMemberRequest(.acceptTransfer, in: scope(.owner, transferId: transfer)))
        XCTAssertNil(FamilyMemberRequest(.leave, in: scope(), directory: try roster()))
        for role in [FamilyRole.viewer, .editor] {
            let me = scope(role, transferId: transfer)
            let accept = try XCTUnwrap(FamilyMemberRequest(.acceptTransfer, in: me))
            XCTAssertEqual(accept.fields, ["transferId": .string(transfer), "action": .string("accept-transfer")])
            XCTAssertTrue(accept.accepts(.object(["grantId": .string(newGrant), "role": .string("owner")])))
            XCTAssertFalse(accept.accepts(.object(["grantId": .string(memberGrant), "role": .string("owner")])))
            let decline = try XCTUnwrap(FamilyMemberRequest(.declineTransfer, in: me))
            XCTAssertEqual(decline.fields, ["transferId": .string(transfer), "action": .string("decline-transfer")])
            XCTAssertTrue(decline.accepts(.object(["transferId": .string(transfer), "state": .string("declined")])))
            XCTAssertFalse(decline.accepts(.object(["transferId": .string(newGrant), "state": .string("declined")])))
            let leave = try XCTUnwrap(FamilyMemberRequest(.leave, in: me))
            XCTAssertEqual(leave.fields, ["action": .string("leave")])
            XCTAssertTrue(leave.accepts(.object(["memberId": .string(member), "removed": .bool(true)])))
            XCTAssertFalse(leave.accepts(.object(["memberId": .string(owner), "removed": .bool(true)])))
            XCTAssertTrue(accept.returnsToList && decline.returnsToList && leave.returnsToList)
        }
    }

    func testArchiveNeedsSoleOwnerAndExplicitConfirmation() throws {
        let me = scope()
        let page = try roster()
        XCTAssertNil(FamilyMemberRequest(.archive, in: me, directory: page))
        XCTAssertNil(FamilyMemberRequest(.archive, in: me))
        let alone = FamilyMemberDirectory(members: [page.members[0]], invitations: page.invitations, transfer: nil)
        let archive = try XCTUnwrap(FamilyMemberRequest(.archive, in: me, directory: alone))
        XCTAssertEqual(archive.fields, ["action": .string("archive"), "confirm": .bool(true)])
        XCTAssertFalse(archive.applies(to: me, directory: page))
        XCTAssertTrue(archive.accepts(.object(["state": .string("archived")])))
        XCTAssertTrue(archive.returnsToList)
    }
}
