import Combine
import Network
import SwiftUI
import UIKit

/// Stay alive when pushing a page or replacing the navigation stack on a grant change.
@MainActor private final class FamilyConnectivity: ObservableObject {
    private var monitor: NWPathMonitor?

    func start(_ session: FamilySession) {
        guard monitor == nil else { return }
        session.begin()
        let next = NWPathMonitor()
        monitor = next
        next.pathUpdateHandler = { [weak self, weak next, weak session] path in
            let online = path.status == .satisfied
            // Loss of connectivity must not wait behind an in-flight discovery request.
            Task { @MainActor in
                guard let self, let next, self.monitor === next, let session else { return }
                await session.setOnline(online)
            }
        }
        next.start(queue: .main)
    }

    func stop(_ session: FamilySession) {
        monitor?.cancel()
        monitor = nil
        session.suspend()
    }
}

@MainActor struct FamilyLedgerView: View {
    @ObservedObject var session: FamilySession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var connectivity = FamilyConnectivity()
    @State private var protectedData = false

    var body: some View {
        Group {
            if phase == .active && protectedData {
                NavigationStack {
                    FamilyLedgerScreen(session: session, ticket: session.generation)
                }.id(session.generation)
            } else {
                ContentUnavailableView("共享内容已锁定", systemImage: "lock.fill")
            }
        }
        .privacySensitive()
        .onAppear { updateAccess() }
        .onChange(of: phase) { _, _ in updateAccess() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            protectedData = false
            connectivity.stop(session)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            updateAccess()
        }
        .onChange(of: session.dismissal) { _, _ in dismiss() }
        .onDisappear { connectivity.stop(session) }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                await session.revalidate()
            }
        }
    }

    private func updateAccess() {
        protectedData = UIApplication.shared.isProtectedDataAvailable
        if phase == .active && protectedData { connectivity.start(session) }
        else { connectivity.stop(session) }
    }
}

/// Names are chosen independently by each owner. Show the server-assigned identifier
/// on both the chooser and the confirmation screens, including two identically named ledgers.
struct FamilyLedgerIdentity: View {
    let name: String
    let spaceId: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(name, systemImage: "person.2.fill").font(.headline)
            Text("账本编号 · " + spaceId)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .privacySensitive()
    }
}

@MainActor struct FamilyLedgerScreen: View {
    @ObservedObject var session: FamilySession
    let ticket: UUID
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @State private var name = ""
    @State private var confirmation: Confirmation?

    private enum Confirmation: Identifiable {
        case create(String)
        case invitation(FamilyDirectory.Invitation, accept: Bool)

        var id: String { title }
        var title: String {
            switch self {
            case .create: return "创建共享账本"
            case .invitation(_, let accept): return accept ? "加入共享账本" : "拒绝邀请"
            }
        }

        var details: String {
            switch self {
            case .create(let name):
                return "「\(name)」将从空账开始，你是唯一所有者。不会带入个人账单。"
            case .invitation(let invite, true):
                return "「\(invite.name)」 · \(invite.role.title)\n账本编号 · \(invite.spaceId)\n所有成员都能看到完整历史和共享备注。所有者可导出限定列的收支明细。退出后，已记账单仍会保留。"
            case .invitation(let invite, false):
                return "账本编号 · \(invite.spaceId)\n拒绝「\(invite.name)」的邀请后，如需加入，须请所有者重新邀请。"
            }
        }
    }

    var body: some View {
        List {
            if privacy.isBalanceHidden {
                ContentUnavailableView("已隐藏共享信息", systemImage: "eye.slash",
                                       description: Text("显示金额后可查看共享账本、邀请和账号编号。"))
                    .jizhangThemedRow()
            } else if ticket == session.generation {
                if let scope = session.current, session.isCurrent(scope) {
                    selected(scope)
                } else {
                    discovery
                }
            }
            Section {
                Button { session.close() } label: { Label("返回个人账本", systemImage: "person.fill") }
                    .accessibilityIdentifier("family.close")
            }.jizhangThemedRow()
        }
        .jizhangThemedList()
        .navigationTitle("家庭共享账本")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("关闭") { session.close() }.accessibilityLabel("返回个人账本")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { privacy.toggleBalanceHidden() } label: {
                    Label(privacy.isBalanceHidden ? "显示金额和共享信息" : "隐藏金额和共享信息",
                          systemImage: privacy.isBalanceHidden ? "eye.slash" : "eye")
                }
            }
        }
        .onChange(of: privacy.isBalanceHidden) { _, hidden in
            if hidden { confirmation = nil; name = "" }
        }
        .alert(item: $confirmation) { choice in
            Alert(title: Text(choice.title), message: Text(choice.details), primaryButton: .default(Text(choice.title)) {
                Task { await confirm(choice) }
            }, secondaryButton: .cancel(Text("取消")))
        }
        .privacySensitive()
    }

    @ViewBuilder private var discovery: some View {
        if !session.message.isEmpty || session.busy || session.directory == nil {
            Section {
                if !session.message.isEmpty { Text(session.message).foregroundStyle(.secondary) }
                if session.busy { ProgressView("正在核对账本与权限…") }
                else if session.directory == nil && session.online { reload }
            }.jizhangThemedRow()
        }
        if let directory = session.directory {
            Section {
                if directory.spaces.isEmpty { Text("还没有加入共享账本").foregroundStyle(.secondary) }
                ForEach(directory.spaces) { space in
                    Button { Task { await session.select(space, generation: ticket) } } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            FamilyLedgerIdentity(name: space.name, spaceId: space.spaceId)
                            Text(space.role.title).foregroundStyle(.secondary)
                            if space.transferId != nil { Text("待确认所有权转让") }
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: { Text("选择共享账本") }
              footer: { Text("同名账本请核对编号。仅限在线使用，离线或离开应用后需重新选择。") }
              .jizhangThemedRow().disabled(session.busy)
            if !directory.invitations.isEmpty {
                Section("收到的邀请") {
                    ForEach(directory.invitations) { invite in
                        VStack(alignment: .leading, spacing: 8) {
                            FamilyLedgerIdentity(name: invite.name, spaceId: invite.spaceId)
                            Text(invite.role.title + " · " + LedgerFormat.date(invite.expiresAt, time: true) + " 到期（北京时间）")
                                .font(.subheadline).foregroundStyle(.secondary)
                            if invite.isExpired {
                                Text("邀请已到期，请刷新列表。")
                            } else {
                                HStack {
                                    Button("查看并加入") { confirmation = .invitation(invite, accept: true) }
                                    Button("拒绝", role: .destructive) { confirmation = .invitation(invite, accept: false) }
                                }.buttonStyle(.bordered)
                            }
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }.jizhangThemedRow().disabled(session.busy)
            }
            Section {
                TextField("账本名称", text: $name).autocorrectionDisabled()
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("创建共享账本") { confirmation = .create(trimmed) }
                    .disabled(!FamilyScope.validName(trimmed))
            } header: { Text("新建空账本") }
              footer: { Text("个人余额、账单和离线草稿均不会共享。") }
              .jizhangThemedRow().disabled(session.busy)
            Section("当前账号") {
                Text(session.server.absoluteString).font(.subheadline)
                Text("我的账号编号").font(.caption).foregroundStyle(.secondary)
                Text(session.userId).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                reload
            }.jizhangThemedRow()
        }
    }

    private var reload: some View {
        Button {
            Task {
                guard ticket == session.generation, !session.busy else { return }
                await session.returnToList("")
            }
        } label: { Label("刷新账本和邀请", systemImage: "arrow.clockwise") }
            .disabled(session.busy)
    }

    @ViewBuilder private func selected(_ scope: FamilyScope) -> some View {
        Section {
            FamilyLedgerIdentity(name: scope.name, spaceId: scope.spaceId).textSelection(.enabled)
            Text("当前角色 · " + scope.role.title)
            if scope.transferId != nil { Text("请在「我的权限」中确认所有权转让。") }
            Button("切换账本") {
                Task {
                    guard session.isCurrent(scope) else { return }
                    await session.returnToList("")
                }
            }
        } header: { Text("正在使用") }
          footer: { Text("共享收支和备注对全体成员可见。若上次提交后应用退出，请先核对已有记录，避免重复记账。") }.jizhangThemedRow()
        Section {
            NavigationLink { FamilyBillsView(session: session, scope: scope) } label: {
                Label("共享收支", systemImage: "list.bullet.rectangle")
            }
            NavigationLink { FamilyMembersView(session: session, scope: scope) } label: {
                Label(scope.role == .owner ? "成员管理" : "我的权限", systemImage: "person.badge.key.fill")
            }
            if scope.role == .owner {
                NavigationLink { FamilyExportsView(session: session, scope: scope) } label: {
                    Label("审计与导出", systemImage: "square.and.arrow.up")
                }
            }
        }.jizhangThemedRow()
    }

    private func confirm(_ choice: Confirmation) async {
        guard !privacy.isBalanceHidden, session.generation == ticket else { return }
        switch choice {
        case .create(let value): await session.create(name: value, generation: ticket)
        case .invitation(let invite, let accept): await session.respond(to: invite, accept: accept, generation: ticket)
        }
    }
}
