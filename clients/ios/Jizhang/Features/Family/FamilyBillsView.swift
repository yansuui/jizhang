import SwiftUI

@MainActor struct FamilyBillsView: View {
    private struct Editor: Identifiable {
        let id = UUID()
        let book: FamilyBillBook
        let original: FamilyBill?
    }

    @ObservedObject private var session: FamilySession
    @ObservedObject private var receipts: FamilyBillReceipts
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @StateObject private var store: FamilyBillStore
    private let scope: FamilyScope
    @State private var editor: Editor?
    @State private var ending: FamilyBillTicket?
    @Environment(\.scenePhase) private var phase
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(session: FamilySession, scope: FamilyScope) {
        self.session = session
        self.scope = scope
        self.receipts = session.billReceipts
        _store = StateObject(wrappedValue: FamilyBillStore(session: session, scope: scope))
    }

    private var active: Bool { phase == .active && session.isCurrent(scope) }
    private var visible: Bool { active && !privacy.isBalanceHidden }
    private var canWrite: Bool { visible && store.writable }
    private var sending: Bool { receipts.sending(in: scope) }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            if visible {
                header
                if let ticket = receipts.pending(in: scope) { pending(ticket) }
                if let book = store.book, book.scope == scope {
                    overview(book)
                    transactions(book)
                }
            } else if active {
                ContentUnavailableView("共享收支已隐藏", systemImage: "eye.slash",
                    description: Text("请先在家庭共享账本页显示金额，再核对账户和收支。"))
                    .jizhangThemedRow()
            }
        }
        .jizhangThemedList()
        .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        .navigationTitle("共享收支")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if visible && scope.role != .viewer {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if canWrite, let book = store.book { editor = Editor(book: book, original: nil) }
                    } label: { Label("新增共享账单", systemImage: "plus") }
                    .disabled(!canWrite).accessibilityIdentifier("family.bills.add")
                }
            }
        }
        .task(id: visible) {
            if visible { await store.open() } else { stop() }
        }
        .onDisappear { stop() }
        .refreshable { if visible { await store.refresh() } }
        .onChange(of: sending) { wasSending, nowSending in
            // A confirmation may have finished on a previous instance of this page.
            if wasSending && !nowSending && visible && !store.busy && store.book == nil && store.notice == nil {
                Task { await store.refresh() }
            }
        }
        .sheet(item: $editor) { target in
            if canWrite && target.book.id == store.book?.id {
                FamilyBillEditor(session: session, book: target.book, original: target.original) { change in
                    guard canWrite, change.bookId == store.book?.id else { return }
                    editor = nil
                    Task { await store.confirm(change) }
                }
            }
        }
        .confirmationDialog("结束回执查询？", isPresented: Binding(
            get: { ending != nil }, set: { if !$0 { ending = nil } }
        ), titleVisibility: .visible, presenting: ending) { ticket in
            Button("已核对收支，结束查询", role: .destructive) {
                if visible { store.acknowledgeReview(ticket) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("这笔操作仍可能已生效。结束后将清除本次查询编号，不会重新提交。")
        }
    }

    private func stop() {
        editor = nil
        ending = nil
        store.close()
    }

    private var header: some View {
        Section {
            FamilyBillDestination(scope: scope)
            if let notice = store.notice { Text(notice).font(.subheadline) }
            if let error = store.error {
                Text(error).font(.subheadline)
                Button("重新读取") { Task { await store.refresh() } }.disabled(store.busy)
            }
            if store.busy && !sending { ProgressView("正在核对共享账本…") }
        }.jizhangThemedRow()
    }

    private func pending(_ ticket: FamilyBillTicket) -> some View {
        Section {
            if sending {
                ProgressView("正在提交共享账单…")
            } else {
                Label("上次\(ticket.action)结果未知", systemImage: "exclamationmark.triangle").font(.headline)
                Text("只查询原操作的回执，不会重新发送。请先核对这笔收支。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("查询回执") { Task { await store.check(ticket) } }
                    .disabled(store.busy).accessibilityIdentifier("family.bills.receipt")
                if store.missingReceipt == ticket && store.book != nil {
                    Button("已核对收支，结束查询…") { ending = ticket }.disabled(store.busy)
                }
            }
        }.jizhangThemedRow()
    }

    private func overview(_ book: FamilyBillBook) -> some View {
        Section("共享账户与全部收支") {
            DisclosureGroup {
                ForEach(book.accounts.items) { account in
                    let label = account.name + (account.disabled ? "（已停用）" : "")
                    FamilyBillAmount(title: label, cents: account.balanceCents)
                }
            } label: {
                FamilyBillAmount(title: "账户总余额", cents: book.accounts.totalBalanceCents)
            }
            FamilyBillAmount(title: "收入", cents: book.summary.incomeCents, type: 1)
            FamilyBillAmount(title: "支出", cents: book.summary.expenseCents, type: 0)
            FamilyBillAmount(title: "结余", cents: book.summary.surplusCents)
            DisclosureGroup("收支分类") {
                ForEach(book.categories.items) { category in
                    Text((category.type == 0 ? "支出 · " : "收入 · ") + category.name)
                }
            }
        }.jizhangThemedRow()
    }

    private func transactions(_ book: FamilyBillBook) -> some View {
        Section {
            if book.items.isEmpty {
                Label("还没有共享收支", systemImage: "list.bullet.rectangle")
                if scope.role != .viewer {
                    Button("记第一笔") { editor = Editor(book: book, original: nil) }.disabled(!canWrite)
                }
            }
            ForEach(book.items) { item in
                if scope.role == .owner {
                    Button { editor = Editor(book: book, original: item) } label: {
                        FamilyBillRow(book: book, fields: item.fields, editable: true)
                    }.buttonStyle(.plain).disabled(!canWrite).accessibilityHint("核对、更正或删除共享账单")
                } else {
                    FamilyBillRow(book: book, fields: item.fields)
                }
            }
            if book.nextCursor != nil {
                Button("加载更多（已读 \(book.items.count) / \(book.total) 笔）") { Task { await store.next() } }
                    .disabled(store.busy).accessibilityIdentifier("family.bills.more")
            }
        } header: {
            Text("全部记录 · \(book.total) 笔")
        } footer: {
            Text("按北京时间显示。共享账单及备注对本空间全体成员可见。")
        }.jizhangThemedRow()
    }
}

private struct FamilyBillDestination: View {
    let scope: FamilyScope

    private var role: String {
        switch scope.role {
        case .owner: return "所有者 · 可新增、更正和删除"
        case .editor: return "记账成员 · 可新增收支"
        case .viewer: return "只读成员"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FamilyLedgerIdentity(name: scope.name, spaceId: scope.spaceId)
            Text("共享账本 · " + role).font(.subheadline).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true).privacySensitive()
    }
}

private struct FamilyBillAmount: View {
    let title: String
    let cents: Int64
    var type: Int? = nil
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    private var amount: some View {
        let palette = preset.palette(for: colorScheme)
        let ink = type == 1 ? palette.incomeTint : palette.expenseTint
        let color = type == nil ? Color.primary : palette.readableTint(ink, minimumContrast: 4.5)
        return Text(LedgerFormat.wrappingMoney(cents))
            .font(.body.weight(.semibold)).foregroundStyle(color).monospacedDigit()
            .accessibilityLabel(LedgerFormat.money(cents)).privacySensitive()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { Text(title).fixedSize(); Spacer(minLength: 10); amount.fixedSize() }
            VStack(alignment: .leading, spacing: 4) { Text(title); amount }
        }.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

private struct FamilyBillRow: View {
    let book: FamilyBillBook
    let fields: FamilyBillFields
    var editable = false

    var body: some View {
        let title = (fields.type == 0 ? "支出 · " : "收入 · ") + book.category(fields.categoryId)
        VStack(alignment: .leading, spacing: 5) {
            FamilyBillAmount(title: title, cents: fields.amountCents, type: fields.type)
            Text(book.account(fields.accountId) + " · " + LedgerFormat.date(fields.date, time: true))
                .font(.footnote).foregroundStyle(.secondary)
            if !fields.note.isEmpty { Text(fields.note).font(.subheadline) }
            if editable { Label("核对或更正", systemImage: "pencil").font(.caption).foregroundStyle(.secondary) }
        }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle()).privacySensitive()
    }
}

@MainActor private struct FamilyBillEditor: View {
    @ObservedObject var session: FamilySession
    let book: FamilyBillBook
    let original: FamilyBill?
    let confirm: (FamilyBillChange) -> Void
    @ObservedObject private var privacy = HomePrivacyStore.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft: FamilyBillDraft
    @State private var review: FamilyBillChange?
    @State private var warning: String?

    init(session: FamilySession, book: FamilyBillBook, original: FamilyBill?,
         confirm: @escaping (FamilyBillChange) -> Void) {
        self.session = session
        self.book = book
        self.original = original
        self.confirm = confirm
        _draft = State(initialValue: FamilyBillDraft(book: book, original: original))
    }

    private var active: Bool {
        phase == .active && session.isCurrent(book.scope) && !privacy.isBalanceHidden
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        NavigationStack {
            Form {
                if active {
                    Section { FamilyBillDestination(scope: book.scope) }.jizhangThemedRow()
                    if let review { preview(review) } else { form }
                }
            }
            .id(review?.ticket.operationId)
            .jizhangThemedList().jizhangDecimalKeyboardToolbar()
            .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
            .navigationTitle(review == nil ? (original == nil ? "新增共享账单" : "核对共享账单") : "确认共享收支")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }.privacySensitive()
    }

    @ViewBuilder private var form: some View {
        Section {
            Picker("收支类型", selection: $draft.type) {
                Text("支出").tag(0)
                Text("收入").tag(1)
            }.pickerStyle(.segmented)
                .onChange(of: draft.type) { _, _ in draft.categoryId = "" }
            TextField("金额（元）", text: $draft.amount)
                .keyboardType(.decimalPad).monospacedDigit().accessibilityLabel("金额，元")
            Picker("共享账户", selection: $draft.accountId) {
                if !book.accounts.items.contains(where: { !$0.disabled && $0.id == draft.accountId }) {
                    Text("请重新选择").tag(draft.accountId)
                }
                ForEach(book.accounts.items.filter { !$0.disabled }) { Text($0.name).tag($0.id) }
            }
            Picker("分类", selection: $draft.categoryId) {
                Text("请选择").tag("")
                ForEach(book.categories.items.filter { $0.type == draft.type }) { Text($0.name).tag($0.id) }
            }
            dateFields
            TextField("备注（选填）", text: $draft.note, axis: .vertical)
                .autocorrectionDisabled().accessibilityLabel("共享备注")
        } footer: {
            Text("本空间所有成员都能看到备注。请勿填写私人信息。")
        }.jizhangThemedRow()
        Section {
            if let warning { Text(warning).font(.subheadline) }
            Button(original == nil ? "核对新增" : "核对更正") { prepare() }
                .accessibilityIdentifier("family.bills.review")
            if let original {
                Button("删除这笔共享账单…", role: .destructive) {
                    review = FamilyBillChange(book: book, original: original, values: nil)
                }
            }
        }.jizhangThemedRow()
    }

    private var dateFields: some View {
        let range = Date(timeIntervalSince1970: 946_684_800)...Date().addingTimeInterval(86_400)
        return VStack(alignment: .leading, spacing: 6) {
            Text("日期和时间（北京时间）")
            DatePicker("日期", selection: $draft.date, in: range, displayedComponents: .date)
                .labelsHidden().accessibilityLabel("北京日期")
            DatePicker("时间", selection: $draft.date, in: range, displayedComponents: .hourAndMinute)
                .labelsHidden().accessibilityLabel("北京时间")
        }
        .environment(\.calendar, LedgerBillDates.calendar)
        .environment(\.timeZone, LedgerBillDates.calendar.timeZone)
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private func prepare() {
        guard active else { return }
        do {
            let values = try draft.values()
            if values == original?.fields { warning = "账单内容没有变化。"; return }
            guard let change = FamilyBillChange(book: book, original: original, values: values) else {
                warning = "请检查日期，并选择可用的共享账户和分类。"
                return
            }
            warning = nil
            review = change
        } catch { warning = error.localizedDescription }
    }

    @ViewBuilder private func preview(_ change: FamilyBillChange) -> some View {
        if let original = change.original {
            Section(change.values == nil ? "即将删除的原单" : "原单") {
                FamilyBillRow(book: book, fields: original.fields)
            }.jizhangThemedRow()
        }
        if let fields = change.values {
            Section(change.original == nil ? "即将新增" : "更正后") {
                FamilyBillRow(book: book, fields: fields)
            }.jizhangThemedRow()
        }
        Section {
            Text(change.values == nil ? "删除后，所有成员的收支和账户余额将同步更新。变更历史保留。" :
                 "确认后会更新这本共享账的收支和账户余额，所有成员均可查看。")
                .font(.subheadline).foregroundStyle(.secondary)
            Button(role: change.values == nil ? .destructive : nil) {
                guard active, review?.ticket == change.ticket else { return }
                confirm(change)
            } label: {
                Text("确认\(change.ticket.action)「\(book.scope.name)」中的账单")
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            }.accessibilityIdentifier("family.bills.confirm")
            Button("返回核对") { review = nil }
        }.jizhangThemedRow()
    }
}
