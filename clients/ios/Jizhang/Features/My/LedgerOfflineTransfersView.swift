import SwiftUI

@MainActor struct LedgerOfflineTransfersLink: View {
    let api: APIClient
    @ObservedObject var mutation: LedgerTransferMutation

    var body: some View {
        NavigationLink {
            LedgerOfflineTransfersView(api: api, mutation: mutation).id(api.identity)
        } label: {
            HStack {
                Label("离线转账", systemImage: "arrow.left.arrow.right")
                Spacer()
                if mutation.storageUnavailable {
                    Text("需核对")
                } else if mutation.pending?.queued == true {
                    Text("待同步")
                } else if mutation.pending != nil {
                    Text("结果未明")
                } else if mutation.outstanding > 0 {
                    Text("\(mutation.outstanding) 笔待处理")
                } else {
                    Text("草稿与同步")
                }
            }
            .font(.subheadline)
            .frame(minHeight: 44)
        }
        .accessibilityIdentifier("transfers.offline")
    }
}

@MainActor struct LedgerOfflineTransfersView: View {
    let api: APIClient
    @ObservedObject var mutation: LedgerTransferMutation
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var scheme
    @State private var editing: LedgerLocalTransfer?
    @State private var removal: LedgerLocalTransfer?
    @State private var problem: String?

    var body: some View {
        let palette = preset.palette(for: scheme)
        List {
            if mutation.storageUnavailable {
                Section {
                    Text(mutation.notice ?? LedgerOfflineError.unavailable.localizedDescription)
                    Button("重新读取") { mutation.restore() }
                }.jizhangThemedRow()
            } else {
                if mutation.pending != nil {
                    LedgerTransferRecovery(api: api, mutation: mutation, allowManualCheck: true) {}
                        .jizhangThemedRow()
                }
                Section {
                    if let problem { Text(problem) }
                    if mutation.pending == nil, let notice = mutation.notice { Text(notice) }
                    Text("草稿只保存在本机。确认后会在前台联网时同步。每次只能有一笔转账待同步或待核对，余额以服务端为准。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.jizhangThemedRow()
                if mutation.entries.isEmpty && mutation.pending == nil {
                    LedgerEmptyView(title: "暂无本机转账", message: "在「我的 → 转账」新建转账时点「存草稿」，可稍后继续编辑。",
                                    symbol: "tray").jizhangThemedRow()
                }
                rows("草稿与同步失败", posted: false)
                rows("最近已入账 · 最多 20 笔", posted: true)
            }
        }
        .jizhangThemedList()
        .navigationTitle("离线转账")
        .navigationBarTitleDisplayMode(.inline)
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .sheet(item: $editing) { entry in
            LedgerTransferEditor(api: api, mutation: mutation, localID: entry.id) { editing = nil }
        }
        .confirmationDialog("移除本机转账记录？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { entry in
            Button("确认移除", role: .destructive) {
                do { try mutation.removeLocal(entry.id, api: api); problem = nil }
                catch { problem = error.localizedDescription }
            }
        } message: { _ in
            Text("已入账的转账会保留在服务端。")
        }
    }

    @ViewBuilder private func rows(_ title: String, posted: Bool) -> some View {
        let entries = mutation.entries.filter { ($0.status == .posted) == posted }
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries) { entry in
                    row(entry).jizhangThemedRow()
                }
            }
        }
    }

    private func row(_ entry: LedgerLocalTransfer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.status.title).font(.caption.weight(.semibold))
            Text(entry.accountNames).font(.headline)
            if privacy.isBalanceHidden {
                Text("••••").accessibilityLabel("金额已隐藏")
            } else {
                if let cents = try? LedgerTransactionDraft.cents(entry.draft.amount) {
                    Text(LedgerFormat.wrappingMoney(cents)).monospacedDigit()
                } else { Text("金额待填写") }
                if !entry.draft.note.isEmpty { Text(entry.draft.note).lineLimit(3) }
            }
            Text(LedgerFormat.date(LedgerBillDates.milliseconds(entry.draft.date), time: true))
                .font(.caption).foregroundStyle(.secondary)
            if entry.status == .failed {
                Text("未入账。请重新核对账户、金额和日期。").font(.footnote)
            }
            if entry.status != .posted {
                Button("继续编辑") { editing = entry }.disabled(mutation.locked)
            }
            Button("移除本机记录", role: .destructive) { removal = entry }.disabled(mutation.busy)
        }
        .privacySensitive()
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }
}
