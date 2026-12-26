import SwiftUI

/// The in-app explanation of the home-screen widgets: whether this installed signature can share
/// data at all, what the widgets currently show, and how to add them.
@MainActor struct LedgerWidgetStatusView: View {
    let api: APIClient
    let userID: String
    @State private var snapshot: LedgerWidgetSnapshot?
    @State private var syncGate = MyAsyncActionGate()
    @State private var syncTask: Task<Void, Never>?
    @State private var notice: String?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }
    private var syncing: Bool { syncGate.pending }

    private var store: LedgerWidgetSnapshotStore { .shared }

    var body: some View {
        List {
            Group {
                Section {
                    if store.isAvailable {
                        Label("主 App 已连接共享容器", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(palette.readableTint(palette.incomeTint, minimumContrast: 4.5))
                    } else {
                        Label("当前安装无法共享小组件数据", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.readableTint(palette.warningTint, minimumContrast: 4.5))
                    }
                    Text(store.isAvailable
                         ? "如果桌面仍提示共享权限异常，请检查小组件扩展的签名是否也包含下方 App Group。"
                         : "主 App 无法访问共享容器。请用支持 App Groups 的工具为主 App 和小组件扩展签名，给两者分配同一个组，再安装并同步。手机设置里没有此权限的开关。")
                        .font(.footnote).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(store.isAvailable ? "已连接的 App Group" : "项目默认 App Group")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(LedgerWidgetSnapshotStore.sharedGroup?.identifier ?? LedgerWidgetSnapshotStore.appGroupIdentifier)
                            .font(.footnote.monospaced()).textSelection(.enabled)
                    }
                } header: {
                    Text("共享数据")
                }

                Section("本机汇总快照") {
                    if let snapshot {
                        LedgerFieldRow(title: "账户总余额", value: snapshot.totalBalanceCents.map { LedgerFormat.money($0) } ?? "无")
                        LedgerFieldRow(title: "本月收入", value: snapshot.monthIncomeCents.map { LedgerFormat.money($0) } ?? "无")
                        LedgerFieldRow(title: "本月支出", value: snapshot.monthExpenseCents.map { LedgerFormat.money($0) } ?? "无")
                        ForEach(LedgerPurpose.allCases) { purpose in
                            LedgerFieldRow(title: purpose.title,
                                           value: snapshot.purpose(purpose).map { LedgerFormat.money($0.balanceCents) } ?? "无")
                        }
                        LedgerFieldRow(title: "最近同步", value: LedgerFormat.date(snapshot.updatedAt, time: true))
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(store.isAvailable ? "还没有同步数据" : "无法读取快照", systemImage: "rectangle.3.group").font(.headline)
                            Text(store.isAvailable
                                 ? "点「立即同步」更新共享文件，桌面显示时间由系统决定。"
                                 : "请在首页查看余额，在「计划」查看四用途资金。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Button {
                        syncNow()
                    } label: {
                        HStack {
                            Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                            Spacer(minLength: 8)
                            if syncing { ProgressView().controlSize(.small) }
                        }.frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .disabled(syncing || !store.isAvailable)
                    if let notice {
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("同步只读取服务器汇总，账单明细、备注和登录凭证不会进入共享文件。")
                }

                Section("添加到桌面") {
                    Text("1. 回到桌面，长按空白处 → 左上角「+」\n2. 搜索「记账」，选择「记账概览」或「四用途」\n3. 选择小、中、大尺寸后点「添加小组件」")
                        .font(.subheadline)
                    Text("小组件内容来自服务器汇总，不会自行加减账单。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.jizhangThemedRow()
                .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }
        .jizhangThemedList()
        .navigationTitle("桌面小组件")
        .navigationBarTitleDisplayMode(.inline)
        .task { snapshot = currentSnapshot() }
        .refreshable { snapshot = currentSnapshot() }
        .onDisappear { syncTask?.cancel(); syncTask = nil }
    }

    private func currentSnapshot() -> LedgerWidgetSnapshot? {
        let value = store.load()
        return value?.ownerKey == LedgerWidgetSync.ownerKey(api: api, userID: userID) ? value : nil
    }

    private func syncNow() {
        guard store.isAvailable else {
            notice = "当前安装不支持小组件数据共享。"
            return
        }
        // Claim before scheduling the Task; fast repeated taps never launch concurrent syncs.
        guard let ticket = syncGate.begin() else { return }
        notice = nil
        syncTask = Task {
            defer { syncGate.finish(ticket); syncTask = nil }
            let wrote = await LedgerWidgetSync.shared.refresh(api: api, userID: userID)
            guard !Task.isCancelled else { return }
            snapshot = currentSnapshot()
            if wrote {
                notice = "已写入共享文件并请求系统更新小组件。"
            } else if snapshot != nil {
                notice = "暂时读不到服务器汇总，小组件保留上次同步的金额。"
            } else {
                notice = "暂时读不到服务器汇总，请检查网络后重试。"
            }
        }
    }
}
