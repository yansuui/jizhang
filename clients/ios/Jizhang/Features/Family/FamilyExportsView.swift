import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor struct FamilyExportsView: View {
    @ObservedObject private var session: FamilySession
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: FamilyExportStore
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var first: Date
    @State private var last: Date
    @State private var work: Task<Void, Never>?
    private let scope: FamilyScope

    init(session: FamilySession, scope: FamilyScope) {
        self.session = session
        self.scope = scope
        _store = StateObject(wrappedValue: FamilyExportStore(session: session, scope: scope))
        let now = Date()
        _first = State(initialValue: FamilyExportRange.calendar.dateInterval(of: .month, for: now)?.start ?? now)
        _last = State(initialValue: now)
    }

    private var authorized: Bool { scope.role == .owner && session.isCurrent(scope) }
    private var visible: Bool { authorized && !privacy.isBalanceHidden }
    private var range: FamilyExportRange? { FamilyExportRange(first: first, last: last) }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            if visible {
                Group {
                    if let pending = store.pending { confirmation(pending) }
                    else { selection }
                    if let notice = store.exportNotice {
                        Section { Text(notice).fixedSize(horizontal: false, vertical: true) }
                    }
                    if store.busy { ProgressView("正在核对…") }
                    audit
                }.jizhangThemedRow()
            } else if authorized {
                ContentUnavailableView("内容已隐藏", systemImage: "eye.slash",
                    description: Text("请先在首页显示金额，再查看操作记录或导出收支。"))
                    .jizhangThemedRow()
            } else {
                ContentUnavailableView("仅当前所有者可查看", systemImage: "lock").jizhangThemedRow()
            }
        }
        .jizhangThemedList()
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .navigationTitle("审计与导出")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: visible) {
            if visible { await store.open() } else { stop() }
        }
        .onDisappear { stop() }
        .refreshable { if visible { await store.refresh() } }
        .sheet(item: Binding(get: { visible ? store.share : nil }, set: { value in
            if value == nil { store.endSharing() }
        })) { share in
            FamilyExportActivity(share: share) {
                if store.share?.id == share.id { store.endSharing() }
            }
        }
    }

    private func stop() {
        work?.cancel()
        work = nil
        store.close()
        let now = Date()
        first = FamilyExportRange.calendar.dateInterval(of: .month, for: now)?.start ?? now
        last = now
    }

    private var selection: some View {
        Section {
            FamilyLedgerIdentity(name: scope.name, spaceId: scope.spaceId)
            dayPicker("开始日期", value: $first)
            dayPicker("结束日期", value: $last)
            if let range {
                Button { store.prepare(range) } label: {
                    Label("核对导出范围", systemImage: "doc.text.magnifyingglass")
                        .frame(minHeight: 44).fixedSize(horizontal: false, vertical: true)
                }.accessibilityIdentifier("family.export.review")
            } else {
                Text("请确认日期有效，结束日期不能早于开始日期。")
            }
        } header: { Text("共享收支 CSV") } footer: {
            Text("按北京时间选择，含开始日和结束日。仅导出这本共享账的未删除普通收支。")
        }
        .disabled(store.busy)
    }

    private func dayPicker(_ title: String, value: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).accessibilityHidden(true)
            DatePicker(title, selection: value, displayedComponents: .date)
                .datePickerStyle(.compact).labelsHidden()
                .environment(\.calendar, FamilyExportRange.calendar)
                .environment(\.timeZone, FamilyExportRange.calendar.timeZone)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .frame(minHeight: 44)
        }
    }

    private func confirmation(_ request: FamilyExportRequest) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                FamilyLedgerIdentity(name: scope.name, spaceId: scope.spaceId)
                Text(request.range.label).monospacedDigit()
                Text("北京时间，含首尾两天。仅导出未删除的普通收支。")
                Text("仅含六列").font(.headline)
                Text("账单编号、时间（毫秒）、收支类型（0 支出、1 收入）、金额（分）、账户名称、分类名称。")
                Text("不含备注、标签、照片、成员或个人账本。保存或分享给其他应用的副本无法撤回。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
            Button {
                work = Task { if visible { await store.confirm(request) } }
            } label: {
                Label("确认导出并分享", systemImage: "square.and.arrow.up")
                    .frame(minHeight: 44).fixedSize(horizontal: false, vertical: true)
            }.accessibilityIdentifier("family.export.confirm")
            Button("返回修改", role: .cancel) { store.cancelConfirmation(request) }.frame(minHeight: 44)
        } header: { Text("确认共享账本和范围") } footer: {
            Text("文件只交付一次。关闭分享面板后如需重下，请重新确认。")
        }
    }

    private var audit: some View {
        Section {
            Button { work = Task { await store.refresh() } } label: {
                Label("刷新操作记录", systemImage: "arrow.clockwise").frame(minHeight: 44)
            }
            if let notice = store.auditNotice { Text(notice) }
            if store.audit.items.isEmpty && !store.busy && store.auditNotice == nil {
                Text("暂无操作记录").foregroundStyle(.secondary)
            }
            ForEach(store.audit.items) { event in
                DisclosureGroup {
                    eventDetails(event)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(event.title).font(.headline)
                        Text("第 \(event.seq) 条 · \(LedgerFormat.date(event.createdAt, time: true))")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let delivery = event.delivery { Text(delivery.label).font(.subheadline) }
                    }.fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                }
            }
            if store.audit.nextCursor != nil {
                Button("查看更早的记录") { work = Task { await store.loadMore() } }
                    .frame(minHeight: 44).accessibilityIdentifier("family.audit.more")
            }
        } header: { Text("操作记录 · 北京时间") } footer: {
            Text("按操作顺序倒排。发送完成仅表示服务器已发出文件，不能确认接收方保存成功。")
        }
        .disabled(store.busy || store.pending != nil)
    }

    private func eventDetails(_ event: FamilyAuditEvent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let actor = event.actorId {
                Text(actor == scope.userId ? "操作人（我）" : "操作人").font(.subheadline.weight(.semibold))
                Text(verbatim: actor)
            } else { Text("系统操作") }
            if let role = event.role { Text("相关角色 · \(role.title)") }
            if let range = event.range, let count = event.rowCount { Text("\(range.label) · \(count) 笔") }
            if event.resourceId != event.operationId {
                Text("对象编号").font(.subheadline.weight(.semibold))
                Text(verbatim: event.resourceId)
            }
            if let grant = event.grantId {
                Text("授权编号").font(.subheadline.weight(.semibold))
                Text(verbatim: grant)
            }
            if let operation = event.operationId {
                Text("操作编号").font(.subheadline.weight(.semibold))
                Text(verbatim: operation)
            }
            if event.statusRequest(in: scope) != nil {
                Button("仅查询这次发送状态") { work = Task { await store.check(event) } }
                    .buttonStyle(.borderless).frame(minHeight: 44)
            }
        }.font(.footnote).fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor private struct FamilyExportActivity: UIViewControllerRepresentable {
    let share: FamilyExportShare
    let finished: @MainActor () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let provider = NSItemProvider()
        provider.suggestedName = "jizhang-shared-transactions.csv"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.commaSeparatedText.identifier, visibility: .all) { [weak share] complete in
            Task { @MainActor in
                guard !HomePrivacyStore.shared.isBalanceHidden, let data = share?.read() else {
                    complete(nil, CancellationError())
                    return
                }
                complete(data, nil)
            }
            return nil
        }
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { _, _, _, _ in Task { @MainActor in finished() } }
        share.dismiss = { [weak controller] in controller?.dismiss(animated: false) }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
