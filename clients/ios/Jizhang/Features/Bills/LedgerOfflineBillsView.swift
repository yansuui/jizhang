import Network
import SwiftUI

/// The scene owns reachability observation. A callback is a chance to try a
/// read, never proof that the configured server is online or the user is valid.
@MainActor struct LedgerOfflineSync: View {
    let api: APIClient
    let bills: LedgerOfflineBills
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Color.clear.task(id: phase) {
            guard phase == .active else { return }
            let monitor = NWPathMonitor()
            defer { monitor.cancel() }
            let paths = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                monitor.pathUpdateHandler = { path in
                    if path.status == .satisfied { continuation.yield(()) }
                }
                monitor.start(queue: DispatchQueue(label: "Jizhang.OfflineBills"))
            }
            for await _ in paths {
                guard !Task.isCancelled else { break }
                await bills.resume(api: api)
            }
        }
    }
}

@MainActor struct LedgerDraftActions: View {
    let api: APIClient
    @ObservedObject var store: LedgerTransactionEditorStore
    let openTemplates: () -> Void

    var body: some View {
        let templates = store.canUseTemplates(api: api)
        if templates || store.canSaveDraft {
            VStack(alignment: .leading, spacing: 6) {
                if store.isOfflineEdit && store.canSaveDraft {
                    Label(store.usingCachedOptions ? "离线修改原账单 · 确认后联网同步" : "修改原账单 · 存草稿不会改账",
                          systemImage: "square.and.pencil")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                } else if store.usingCachedOptions {
                    Label("离线 · 确认后联网自动同步", systemImage: "wifi.slash")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if templates {
                        Button(action: openTemplates) {
                            Label("常用模板", systemImage: "doc.on.doc")
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("ledger.editor.templates")
                    }
                    Spacer(minLength: 0)
                    if store.canSaveDraft {
                        Button("存草稿") { _ = store.saveDraft(api: api) }
                            .buttonStyle(.jizhangSecondaryCompact)
                            .accessibilityHint("仅保存在本机，可在账单的离线记账中继续编辑")
                    }
                }
                if templates && store.canUndoTemplate {
                    if let warning = store.templateWarning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }
                    Button { store.undoTemplate(api: api) } label: {
                        Label("撤销套用", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
                    }
                    .accessibilityHint("恢复套用前的填写，放弃套用后的修改")
                }
            }
            .font(.subheadline.weight(.semibold))
        }
    }
}

@MainActor struct LedgerOfflineLink: View {
    let api: APIClient
    @ObservedObject var bills: LedgerOfflineBills

    var body: some View {
        NavigationLink {
            LedgerOfflineBillsView(api: api, bills: bills).id(api.identity)
        } label: {
            LedgerCard {
                HStack {
                    Label("离线记账", systemImage: "tray.full")
                    Spacer()
                    if bills.storageUnavailable { Text("需核对") }
                    else if bills.outstanding > 0 { Text("\(bills.outstanding) 笔待处理") }
                    else { Text("草稿与同步") }
                    Image(systemName: "chevron.right")
                }
                .font(.subheadline)
                .frame(minHeight: 44)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bills.offline")
    }
}

@MainActor struct LedgerOfflineBillsView: View {
    let api: APIClient
    @ObservedObject var bills: LedgerOfflineBills
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var scheme
    @State private var editing: LedgerOfflineBill?
    @State private var editingOriginal: LedgerTransaction?
    @State private var removal: LedgerOfflineBill?
    @State private var retrying: LedgerOfflineBill?
    @State private var problem: String?

    private var palette: AppThemePalette { preset.palette(for: scheme) }

    var body: some View {
        List {
            Section {
                if bills.storageUnavailable {
                    Text(LedgerOfflineError.unavailable.localizedDescription).jizhangThemedRow()
                } else if let notice = bills.notice {
                    Text(notice).jizhangThemedRow()
                }
                if let problem { Text(problem).jizhangThemedRow() }
                Button {
                    problem = nil
                    Task { await bills.resume(api: api) }
                } label: {
                    HStack {
                        if bills.syncing { ProgressView() }
                        Label("同步并核对结果", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(bills.syncing || !bills.sending.isEmpty)
                .jizhangThemedRow()
            } footer: {
                Text("草稿仅在本机保存。已确认的普通收支会在应用联网后同步，结果未明时只查回执。余额和统计以服务端为准。")
            }
            LedgerOfflineTransfersLink(api: api, mutation: bills.transfers).jizhangThemedRow()
            if bills.items.isEmpty && bills.recent.isEmpty && !bills.storageUnavailable {
                LedgerEmptyView(title: "暂无本机收支", message: "可在「记一笔」存草稿。联网查看普通账单详情后，也可在这里离线修改。",
                                symbol: "tray").jizhangThemedRow()
            }
            rows(title: "待处理", posted: false)
            recentBills
            rows(title: "最近已同步 · 最多 20 笔", posted: true)
        }
        .jizhangThemedList()
        .navigationTitle("离线记账")
        .navigationBarTitleDisplayMode(.inline)
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .refreshable { await bills.resume(api: api) }
        .sheet(item: $editing) { item in
            LedgerTransactionEditor(api: api, localID: item.id) { editing = nil }
        }
        .sheet(item: $editingOriginal) { original in
            LedgerTransactionEditor(api: api, transaction: original) { editingOriginal = nil }
        }
        .confirmationDialog("移除这条本机记录？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { item in
            Button("确认移除", role: .destructive) {
                do { try bills.remove(item.id, api: api) }
                catch { problem = error.localizedDescription }
            }
        } message: { _ in
            Text("移除后不再同步。已入账的账单会保留在服务端。")
        }
        .confirmationDialog("核对并用原编号重试？", isPresented: Binding(
            get: { retrying != nil }, set: { if !$0 { retrying = nil } }
        ), titleVisibility: .visible, presenting: retrying) { item in
            Button("核对并重试") { Task { await bills.resume(api: api, retryID: item.id) } }
        } message: { _ in
            Text("先查询回执，只有服务端仍未找到记录时才重发原提交。")
        }
    }

    @ViewBuilder private var recentBills: some View {
        let recent = bills.recent.filter { !bills.hasEdit($0.id) }
        if !recent.isEmpty && !bills.storageUnavailable {
            Section {
                ForEach(recent) { bill in
                    let meta = bills.picker
                    VStack(alignment: .leading, spacing: 6) {
                        Text(bill.type.title + " · " + meta.categoryName(bill.categoryId) + " · " + meta.accountName(bill.accountId))
                            .font(.headline)
                        if privacy.isBalanceHidden {
                            Text("••••").accessibilityLabel("金额已隐藏")
                        } else {
                            Text(LedgerFormat.wrappingMoney(bill.amountCents)).monospacedDigit()
                            if !bill.note.isEmpty { Text(bill.note).lineLimit(3) }
                        }
                        Text(LedgerFormat.date(bill.date, time: true)).font(.caption).foregroundStyle(.secondary)
                        Button("修改原账单") { editingOriginal = bill }
                            .accessibilityIdentifier("bills.offline.edit")
                        Button("移除本机副本") { bills.forgetDetail(bill.id, api: api) }
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 4)
                    .jizhangThemedRow()
                }
            } header: {
                Text("最近查看 · 可离线修改")
            } footer: {
                Text("本机保留最近查看的 20 笔普通收支。联网时会核对原单，遇到冲突需重新确认。移除副本不影响账本。")
            }
        }
    }

    @ViewBuilder private func rows(title: String, posted: Bool) -> some View {
        let entries = bills.items.filter { ($0.status == .posted) == posted }
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries) { item in
                    row(item).jizhangThemedRow()
                }
            }
        }
    }

    private func row(_ item: LedgerOfflineBill) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.original == nil ? item.status.title : (item.status == .posted ? "已修改原账单" : "修改原账单 · " + item.status.title))
                .font(.caption.weight(.semibold))
            Text(item.draft.type.title + " · " + item.categoryName + " · " + item.accountName)
                .font(.headline)
            if privacy.isBalanceHidden {
                Text("••••").accessibilityLabel("金额已隐藏")
            } else {
                if let original = item.original {
                    Text("原金额 " + LedgerFormat.wrappingMoney(original.amountCents)).font(.footnote)
                }
                if let cents = try? LedgerAmountExpression.cents(item.draft.amount) {
                    Text(LedgerFormat.wrappingMoney(cents)).monospacedDigit()
                } else { Text("金额待填写") }
                if !item.draft.note.isEmpty { Text(item.draft.note).lineLimit(3) }
            }
            Text(LedgerFormat.date(LedgerBillDates.milliseconds(item.draft.date), time: true))
                .font(.caption).foregroundStyle(.secondary)
            if let message = item.message { Text(message).font(.footnote) }
            if bills.sending.contains(item.id) {
                ProgressView("正在核对…")
            } else if item.status == .uncertain {
                Button("核对并用原编号重试") { retrying = item }
                    .disabled(bills.syncing)
            } else {
                if item.status.editable {
                    Button("继续编辑") { editing = item }
                }
                Button(item.status == .queued ? "取消同步并移除" : "移除本机记录", role: .destructive) {
                    removal = item
                }
            }
        }
        .buttonStyle(.borderless)
        .disabled(bills.storageUnavailable)
        .padding(.vertical, 4)
    }
}
