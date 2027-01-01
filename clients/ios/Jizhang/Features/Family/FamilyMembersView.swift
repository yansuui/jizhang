import SwiftUI

@MainActor struct FamilyMembersView: View {
    @ObservedObject var session: FamilySession
    let scope: FamilyScope
    @Environment(\.scenePhase) private var phase

    init(session: FamilySession, scope: FamilyScope) {
        self.session = session
        self.scope = scope
    }

    var body: some View {
        if phase == .active, session.isCurrent(scope) {
            FamilyMemberScreen(session: session, scope: scope).id(scope.generation)
        }
    }
}

@MainActor struct FamilyMemberScreen: View {
    let session: any FamilyMemberAccess
    let scope: FamilyScope
    @ObservedObject private var privacy = HomePrivacyStore.shared

    init(session: any FamilyMemberAccess, scope: FamilyScope) {
        self.session = session
        self.scope = scope
    }

    var body: some View {
        Group {
            if privacy.isBalanceHidden {
                ContentUnavailableView("成员信息已隐藏", systemImage: "eye.slash",
                    description: Text("请先在首页显示金额，再核对成员和权限。"))
            } else {
                FamilyMemberList(session: session, scope: scope)
            }
        }
        .navigationTitle(scope.role == .owner ? "成员管理" : "我的权限")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

@MainActor private struct FamilyMemberList: View {
    @StateObject private var store: FamilyMemberStore
    @State private var confirmation: FamilyMemberRequest?
    @State private var recipient = ""
    @State private var role = FamilyRole.viewer
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase

    init(session: any FamilyMemberAccess, scope: FamilyScope) {
        _store = StateObject(wrappedValue: FamilyMemberStore(session: session, scope: scope))
    }

    private var scope: FamilyScope { store.scope }
    private var isConfirming: Binding<Bool> {
        Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollViewReader { proxy in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        FamilyLedgerIdentity(name: scope.name, spaceId: scope.spaceId)
                        Text("我的角色 · " + scope.role.title).font(.subheadline)
                    }.fixedSize(horizontal: false, vertical: true).id("membership")
                    if store.busy { ProgressView("正在核对成员状态…") }
                    if let notice = store.notice { Text(notice).font(.subheadline) }
                } footer: {
                    Text("成员可查看本账本的全部历史收支和备注。只有所有者能管理成员和导出共享收支。")
                }.jizhangThemedRow()
                if scope.role == .owner {
                    if let directory = store.directory { ownerSections(directory) }
                } else {
                    personalSections
                }
            }
            .jizhangThemedList()
            .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
            .scrollDismissesKeyboard(.interactively)
            .disabled(store.busy)
            .onChange(of: store.notice) { _, message in
                if message != nil { proxy.scrollTo("membership", anchor: .top) }
            }
            .task { await store.load() }
            .refreshable { await refreshList() }
        }
        .alert(confirmation?.action.title ?? "确认操作", isPresented: isConfirming,
               presenting: confirmation) { request in
            Button("取消", role: .cancel) { store.cancelConfirmation() }
            Button(request.action.title, role: request.action.destructive ? .destructive : nil) {
                guard phase == .active, !HomePrivacyStore.shared.isBalanceHidden else { return }
                if case .invite = request.action {
                    recipient = ""
                    role = .viewer
                }
                Task { await store.confirm(request) }
            }
        } message: { request in
            Text("「\(scope.name)」\n账本编号 · \(scope.spaceId)\n\(request.action.explanation(in: store.directory))")
        }
        .onDisappear {
            store.close()
            confirmation = nil
            recipient = ""
            role = .viewer
        }
    }

    private func refreshList() async {
        guard confirmation == nil else { return }
        // A nonowner's discovery replaces this page. Let it finish after navigation.
        if scope.role == .owner { await store.refresh() }
        else { await Task { await store.refresh() }.value }
    }

    @ViewBuilder private func ownerSections(_ directory: FamilyMemberDirectory) -> some View {
        if let transfer = directory.transfer,
           let target = directory.members.first(where: { $0.grantId == transfer.targetGrantId }) {
            Section {
                account(target.userId, caption: "等待对方接受")
                action(.cancelTransfer(transfer))
            } header: { Text("所有权转让中") } footer: {
                Text("对方接受前，你仍是所有者。更改对方角色或移除对方会取消转让。")
            }.jizhangThemedRow()
        }
        Section {
            account(scope.userId, caption: "我 · 所有者")
            ForEach(directory.members.filter { $0.role != .owner }, id: \.grantId) { member in
                DisclosureGroup {
                    let nextRole: FamilyRole = member.role == .editor ? .viewer : .editor
                    action(.changeRole(member, nextRole))
                    if directory.transfer == nil { action(.transfer(member)) }
                    action(.remove(member))
                } label: { account(member.userId, caption: member.role.title) }
            }
        } header: { Text("成员 · \(directory.members.count) 人") } footer: {
            Text("只读成员可查看账目。记账成员还可新增收支。成员以账号编号区分。")
        }.jizhangThemedRow()
        invitationForm(directory)
        if !directory.invitations.isEmpty {
            Section {
                ForEach(directory.invitations, id: \.invitationId) { invitation in
                    VStack(alignment: .leading, spacing: 5) {
                        account(invitation.recipientId, caption: invitation.role.title)
                        Text("北京时间 " + LedgerFormat.date(invitation.expiresAt, time: true) + " 到期")
                            .font(.footnote).foregroundStyle(.secondary)
                        action(.revoke(invitation))
                    }
                }
            } header: { Text("待接受的邀请") }.jizhangThemedRow()
        }
        Section {
            if directory.members.count == 1 {
                action(.archive)
            } else {
                Text("如需退出，请展开一位成员并转让所有权，待对方接受后再退出。")
            }
        } footer: {
            Text("仅剩你一人时可以归档。归档后数据保留，无法再在线打开。")
        }.jizhangThemedRow()
    }

    private func invitationForm(_ directory: FamilyMemberDirectory) -> some View {
        let id = FamilyMemberAction.recipientId(recipient)
        let issue = directory.invitationIssue(for: id)
        return Section {
            TextField("对方的账号编号", text: $recipient, axis: .vertical)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.asciiCapable).font(.system(.body, design: .monospaced))
                .lineLimit(1...5).accessibilityIdentifier("family.member.recipient")
            if !recipient.isEmpty, let issue { Text(issue).font(.footnote) }
            Picker("加入后的角色", selection: $role) {
                Text(FamilyRole.viewer.title).tag(FamilyRole.viewer)
                Text(FamilyRole.editor.title).tag(FamilyRole.editor)
            }.pickerStyle(.inline)
            action(.invite(id, role)).disabled(issue != nil)
        } header: { Text("定向邀请") } footer: {
            Text("请向对方索取当前服务器上的账号编号。邀请仅发给该账号，7 天内有效。")
        }.jizhangThemedRow()
    }

    @ViewBuilder private var personalSections: some View {
        if scope.transferId != nil {
            Section {
                Text("所有者希望将这个账本转让给你。接受后，你将负责管理成员和维护共享记录。")
                action(.acceptTransfer)
                action(.declineTransfer)
            } header: { Text("待处理的所有权转让") }.jizhangThemedRow()
        }
        Section {
            account(scope.userId, caption: "我的账号编号")
            Text(scope.role == .editor ? "你可以查看和新增共享收支。更正或删除请联系所有者。" : "你可以查看共享收支，无法写入或修改账目。")
            Button("返回列表核对权限") { Task { await store.refresh() } }
        } footer: { Text("只有所有者可以查看完整成员名单。") }.jizhangThemedRow()
        Section {
            action(.leave)
        } footer: {
            Text("退出后，你将无法继续访问本账本，已记的收支仍保留。再次加入需要新邀请。")
        }.jizhangThemedRow()
    }

    private func account(_ id: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(caption).font(.subheadline.weight(.medium))
            Text(id).font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func action(_ action: FamilyMemberAction) -> some View {
        Button(role: action.destructive ? .destructive : nil) {
            confirmation = store.prepare(action)
        } label: {
            Text(action.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.borderless)
    }
}

private extension FamilyMemberAction {
    var title: String {
        switch self {
        case .invite: return "发送邀请"
        case .revoke: return "撤回邀请"
        case .changeRole(_, let role): return "改为" + role.title
        case .remove: return "移除成员"
        case .transfer: return "转让所有权"
        case .cancelTransfer: return "取消转让"
        case .acceptTransfer: return "接受转让"
        case .declineTransfer: return "拒绝转让"
        case .leave: return "退出共享账本"
        case .archive: return "归档共享账本"
        }
    }

    var destructive: Bool {
        switch self {
        case .archive, .leave, .remove, .revoke, .transfer: return true
        default: return false
        }
    }

    func explanation(in directory: FamilyMemberDirectory?) -> String {
        switch self {
        case .invite(let id, let role):
            return "\(id)\n对方接受后将成为\(role.title)，可查看本账本全部历史收支和备注。邀请 7 天内有效。"
        case .revoke(let invitation):
            return "\(invitation.recipientId)\n撤回后，对方将无法凭此邀请加入。"
        case .changeRole(let member, let role):
            let permission = role == .editor ? "可查看和新增收支" : "只能查看收支"
            return "\(member.userId)\n更改后，对方\(permission)。向此人的待处理转让也会取消。"
        case .remove(let member):
            return "\(member.userId)\n对方将失去访问权限，向此人的转让会取消。原有收支保留，重新加入需要新邀请。"
        case .transfer(let member):
            return "\(member.userId)\n对方接受后将能管理成员、更正收支和导出。你将成为记账成员，待处理邀请全部失效。"
        case .cancelTransfer(let transfer):
            let target = directory?.members.first { $0.grantId == transfer.targetGrantId }
            return (target?.userId ?? "") + "\n对方将无法再接受这次转让，你仍是所有者。"
        case .acceptTransfer:
            return "你将成为唯一所有者，原所有者改为记账成员。待处理的加入邀请全部失效。"
        case .declineTransfer:
            return "双方角色保持不变。如要接手账本，需请所有者再次发起转让。"
        case .leave:
            return "退出后不能继续访问本账本。历史收支仍会保留，重新加入需要新邀请。"
        case .archive:
            return "归档后数据保留，所有在线入口将关闭，待处理邀请全部失效。当前无法重新开放。"
        }
    }
}
