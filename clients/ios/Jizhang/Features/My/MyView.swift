import SwiftUI
import Combine

struct ProfileAvatar: View {
    let username: String
    let diameter: CGFloat
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        ZStack {
            Circle().fill(palette.accent)
            if let first = name.first {
                Text(String(first)).font(.system(size: diameter * 0.46, weight: .semibold))
            } else {
                Image(systemName: "person.fill").font(.system(size: diameter * 0.45))
            }
        }
        .foregroundStyle(palette.onAccent)
        .frame(width: diameter, height: diameter)
    }
}

@MainActor struct MyView: View {
    let api: APIClient
    let user: AuthenticatedUser
    let onLogout: () -> Void
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var resumedImport: ProfileImport?
    #if DEBUG
    @State private var family: FamilySession?
    #endif

    private var palette: AppThemePalette { preset.palette(for: colorScheme) }
    private var security: some View {
        ProfileSecurityView(api: api, user: user, onLogout: onLogout)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 16)
                VStack(alignment: .leading, spacing: 16) {
                    HeroOverviewCard {
                        NavigationLink { security } label: {
                            HStack(spacing: 12) {
                                ProfileAvatar(username: user.username, diameter: 52)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(user.username)
                                        .font(.title3.bold()).foregroundStyle(.primary)
                                        .lineLimit(2).truncationMode(.middle)
                                    Text(user.canManageInvitations ? "管理员 · 账号与安全" : "账号与安全")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                chevron
                            }
                            .contentShape(Rectangle())
                        }
                        Divider()
                        shortcuts
                    }
                    .staggeredAppear(index: 0)

                    ProfileImportReminders(api: api, selection: $resumedImport)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("账本工具").font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary).padding(.horizontal, 6)
                        VStack(spacing: 0) {
                            #if DEBUG
                            if let userId = user.id, !userId.isEmpty {
                                Button { family = api.familySession(for: userId) } label: {
                                    row("家庭共享账本", "person.2.fill", palette.accent,
                                        detail: "在线切换账本、接受邀请与管理成员")
                                }
                                .accessibilityIdentifier("profile.family")
                                Divider().padding(.leading, 66)
                            }
                            #endif
                            NavigationLink(value: HomeDestination.items) {
                                row("物品资产", "shippingbox.fill", palette.chartPalette[2],
                                    detail: "物品清单、贴纸陈列柜与日均成本")
                            }
                            .accessibilityIdentifier("profile.items")
                            Divider().padding(.leading, 66)
                            NavigationLink { LedgerLoansView(api: api).id(api.identity) } label: {
                                row("借入借出", "arrow.left.arrow.right.circle.fill", palette.chartPalette[3],
                                    detail: "查看应收应付，登记本金和利息")
                            }
                            .accessibilityIdentifier("profile.loans")
                            Divider().padding(.leading, 66)
                            NavigationLink { LedgerInvestmentsView(api: api).id(api.identity) } label: {
                                row("投资收益", "chart.line.uptrend.xyaxis", palette.chartPalette[1],
                                    detail: "核对持仓、成本、现金分红和收益")
                            }
                            .accessibilityIdentifier("profile.investments")
                            Divider().padding(.leading, 66)
                            NavigationLink { LedgerExchangeRatesView(api: api).id(api.identity) } label: {
                                row("汇率换算", "globe.asia.australia.fill", palette.chartPalette[3],
                                    detail: "按北京日期试算人民币，查看历史汇率")
                            }
                            .accessibilityIdentifier("profile.exchangeRates")
                            Divider().padding(.leading, 66)
                            NavigationLink { LedgerInstallmentsView(api: api).id(api.identity) } label: {
                                row("分期付款", "calendar.badge.clock", palette.chartPalette[2],
                                    detail: "查看分期表，核对还款和费用")
                            }
                            .accessibilityIdentifier("profile.installments")
                            Divider().padding(.leading, 66)
                            NavigationLink { LedgerRecurringView(api: api).id(api.identity) } label: {
                                row("周期账单", "repeat", palette.chartPalette[1],
                                    detail: "管理规则，逐笔确认后入账")
                            }
                            .accessibilityIdentifier("profile.recurring")
                            Divider().padding(.leading, 66)
                            NavigationLink { ImportOptionsView(api: api) } label: {
                                row("导入账单", "square.and.arrow.down.fill", palette.chartPalette[4],
                                    detail: "微信、支付宝、账本 CSV、图片识账")
                            }
                            Divider().padding(.leading, 66)
                            NavigationLink { ExportOptionsView(api: api) } label: {
                                row("导出与备份", "externaldrive.fill", palette.accent)
                            }
                            Divider().padding(.leading, 66)
                            NavigationLink { LedgerTrashView(api: api) } label: {
                                row("回收站", "trash.fill", palette.expenseTint)
                            }
                        }
                        .padding(.vertical, 4)
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                    .staggeredAppear(index: 1)
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("我的")
        #if DEBUG
        .fullScreenCover(item: $family, onDismiss: { api.family?.suspend() }) { session in
            FamilyLedgerView(session: session)
        }
        #endif
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { ProfileSettingsView(api: api, user: user, onLogout: onLogout) } label: {
                    Label("设置", systemImage: "gearshape")
                }
                .accessibilityIdentifier("profile.settings")
            }
        }
        // Keep the destination mounted when confirmation removes the last reminder.
        .navigationDestination(item: $resumedImport) { source in
            switch source {
            case .platform: NativeBatchImportView(api: api, conversationID: nil, batchID: nil)
            case .csv: NativeCSVImportView(api: api)
            }
        }
    }

    private var shortcuts: some View {
        let count = dynamicTypeSize.isAccessibilitySize ? 2 : 4
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: count), spacing: 16) {
            NavigationLink { LedgerAccountsView(api: api) } label: {
                shortcut("账户", "creditcard.fill", palette.accent)
            }
            NavigationLink { LedgerTransfersView(api: api).id(api.identity) } label: {
                shortcut("转账", "arrow.left.arrow.right", palette.chartPalette[4])
            }
            NavigationLink { LedgerCategoriesView(api: api) } label: {
                shortcut("分类", "square.grid.2x2.fill", palette.chartPalette[1])
            }
            NavigationLink { LedgerTagsView(api: api) } label: {
                shortcut("标签", "tag.fill", palette.chartPalette[2])
            }
        }
    }

    private func shortcut(_ title: String, _ symbol: String, _ color: Color) -> some View {
        VStack(spacing: 8) {
            LedgerSymbol(name: symbol, color: color)
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary).accessibilityHidden(true)
    }

    private func row(_ title: String, _ symbol: String, _ color: Color, detail: String? = nil) -> some View {
        HStack(spacing: 12) {
            LedgerSymbol(name: symbol, color: color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            chevron
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Observes the same standalone stores as the import pages. Opening the profile starts no requests.
@MainActor private struct ProfileImportReminders: View {
    @ObservedObject private var batch: NativeBatchImportStore
    @ObservedObject private var csv: NativeCSVImportStore
    @Binding var selection: ProfileImport?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    init(api: APIClient, selection: Binding<ProfileImport?>) {
        batch = NativeWorkspaceSessions.batch(api, conversationID: nil, batchID: nil)
        csv = NativeWorkspaceSessions.csv(api)
        _selection = selection
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ForEach(ProfileImport.pending(platform: batch, csv: csv), id: \.self) { source in
            Button { selection = source } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checklist").font(.title2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("继续核对导入账单").font(.headline)
                        Text(subtitle(source)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                }
                .foregroundStyle(palette.onAccent)
                .padding(16)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(Rectangle())
            }
        }
    }

    private func subtitle(_ source: ProfileImport) -> String {
        switch source {
        case .csv: return csv.uncertain ? "账本 CSV · 导入结果待核对" : "账本 CSV · 已生成预览"
        case .platform:
            if batch.uncertain { return "微信 / 支付宝 · 导入结果待核对" }
            if batch.analysisRunning { return "微信 / 支付宝 · 正在分析" }
            return "微信 / 支付宝 · 查看当前批次"
        }
    }
}

@MainActor private struct ImportOptionsView: View {
    let api: APIClient

    var body: some View {
        List {
            Section("从文件导入") {
                NavigationLink { NativeBatchImportView(api: api, conversationID: nil, batchID: nil) } label: {
                    Label("微信 / 支付宝导入", systemImage: "doc.on.doc")
                }
                NavigationLink { NativeCSVImportView(api: api) } label: {
                    Label("账本 CSV 导入", systemImage: "doc.text")
                }
            }.jizhangThemedRow()
            Section("从截图导入") {
                NavigationLink { BillImageImportView(api: api) } label: {
                    Label("图片识账", systemImage: "doc.text.viewfinder")
                }
            }.jizhangThemedRow()
        }
        .jizhangThemedList().navigationTitle("导入账单").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor private struct ExportOptionsView: View {
    let api: APIClient

    var body: some View {
        List {
            Section {
                NavigationLink { NativeExportView(api: api) } label: {
                    Label("导出账本", systemImage: "square.and.arrow.up")
                }
                NavigationLink { NativeBackupView(api: api) } label: {
                    Label("账本备份", systemImage: "externaldrive")
                }
            }.jizhangThemedRow()
        }
        .jizhangThemedList().navigationTitle("导出与备份").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor struct ProfileSettingsView: View {
    let api: APIClient
    let user: AuthenticatedUser
    let onLogout: () -> Void
    @ObservedObject private var theme = ThemeStore.shared
    @ObservedObject private var style = BookkeepingStyleStore.shared

    var body: some View {
        List {
            Section("个性化") {
                NavigationLink { ThemeSettingsView(theme: theme) } label: {
                    LabeledContent("主题与外观", value: theme.preset.displayName + " · " + theme.appearance.title)
                }
                NavigationLink { BookkeepingStyleSettingsView(store: style) } label: {
                    LabeledContent("记账方式", value: style.style.title)
                }
                NavigationLink {
                    PaymentCaptureSettingsView(scope: PaymentCapture.scope(server: api.baseURL, userID: user.id))
                } label: {
                    Label("自动记账", systemImage: "text.viewfinder")
                }
            }.jizhangThemedRow()
            Section("提醒与桌面") {
                NavigationLink { DailyReminderSettingsView() } label: { Label("每日提醒", systemImage: "bell") }
                NavigationLink { LedgerWidgetStatusView(api: api, userID: user.id ?? "") } label: {
                    Label("桌面小组件", systemImage: "rectangle.3.group")
                }
            }.jizhangThemedRow()
            Section {
                NavigationLink { ProviderSettingsView(api: api) } label: { Label("AI 配置", systemImage: "sparkles") }
                NavigationLink { ProfileSecurityView(api: api, user: user, onLogout: onLogout) } label: {
                    Label("账号与安全", systemImage: "person.badge.key")
                }
            }.jizhangThemedRow()
        }
        .jizhangThemedList().navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor struct ProfileSecurityView: View {
    let api: APIClient
    let user: AuthenticatedUser
    let onLogout: () -> Void
    @State private var confirmingLogout = false
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            Section {
                LabeledContent("用户名", value: user.username)
                LabeledContent("服务器", value: api.baseURL.host ?? "已连接记账服务").textSelection(.enabled)
            }.jizhangThemedRow()
            Section {
                NavigationLink { NativePasswordView(api: api, onLogout: onLogout) } label: {
                    Label("修改密码", systemImage: "key")
                }
                if user.canManageInvitations {
                    NavigationLink { InvitationManagementView(api: api, user: user) } label: {
                        Label("邀请码管理", systemImage: "person.badge.plus")
                    }
                }
            }.jizhangThemedRow()
            Section {
                Button("退出登录", role: .destructive) { confirmingLogout = true }
                    .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .confirmationDialog("退出当前账本？", isPresented: $confirmingLogout, titleVisibility: .visible) {
                        Button("退出登录", role: .destructive, action: onLogout)
                        Button("取消", role: .cancel) {}
                    } message: { Text("服务器上的账本和对话会保留。") }
            }.jizhangThemedRow()
        }
        .jizhangThemedList().navigationTitle("账号与安全").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor struct LedgerAccountsView: View {
    @ObservedObject private var privacy = HomePrivacyStore.shared
    let api: APIClient
    @StateObject private var resource = LedgerResource<LedgerBalances>()
    @StateObject private var creditCards = LedgerResource<LedgerCreditCards>()
    @State private var selectedCardID: String?
    @Environment(\.scenePhase) private var phase
    @State private var creating = false
    @State private var sorting = false
    @State private var moving = false
    @State private var moveError: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 18)

                VStack(alignment: .leading, spacing: 16) {
                    if let value = resource.value {
                        HeroOverviewCard {
                            HStack {
                                Text("账户总余额").font(.subheadline.weight(.bold))
                                Spacer()
                                StatusBadgePill(title: "\(value.items.count) 个账户", color: palette.accent)
                            }
                            RollingMoneyText(
                                text: LedgerFormat.money(value.totalBalanceCents),
                                font: .system(size: 32, weight: .bold, design: .rounded),
                                color: .primary,
                                minimumScaleFactor: 0.75
                            )
                            Divider().opacity(0.6)
                            HStack(spacing: 16) {
                                LedgerMetric(title: "总资产", value: LedgerFormat.money(value.totalAssetsCents), tint: palette.readableTint(palette.incomeTint, minimumContrast: 4.5))
                                LedgerMetric(title: "总负债", value: LedgerFormat.money(value.totalLiabilitiesCents), tint: palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                            }
                        }

                        if let holdings = value.investmentValueCents {
                            NavigationLink { LedgerInvestmentsView(api: api).id(api.identity) } label: {
                                LedgerCard {
                                    LedgerSectionHeading(title: "总余额已计入持仓")
                                    LedgerFieldRow(title: "持仓估值", value: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(holdings))
                                    if (value.missingPriceCount ?? 0) > 0 && !privacy.isBalanceHidden {
                                        Text("缺少报价的持仓暂按剩余成本计入。").font(.footnote)
                                    }
                                }
                            }.buttonStyle(.plain)
                        }
                        if let receivable = value.receivableCents, let payable = value.payableCents {
                            NavigationLink { LedgerLoansView(api: api).id(api.identity) } label: {
                                LedgerCard {
                                    LedgerSectionHeading(title: "总余额已计入借入借出")
                                    LedgerFieldRow(title: "待收本金", value: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(receivable))
                                    LedgerFieldRow(title: "待还本金", value: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(payable))
                                }
                            }.buttonStyle(.plain)
                        }
                        if let cards = creditCards.value, creditCards.error == nil, !sorting {
                            LedgerCardReminders(cards: cards) { selectedCardID = $0 }
                        }
                        if let message = creditCards.error {
                            Text("还款提醒暂不可用。" + message).font(.footnote).foregroundStyle(.secondary)
                        }
                        if value.items.isEmpty {
                            LedgerEmptyView(title: "暂无账户", symbol: "creditcard")
                        } else {
                            LedgerCard {
                                LedgerSectionHeading(title: sorting ? "调整顺序" : "全部账户")
                                if let moveError { Text(moveError).font(.footnote).foregroundStyle(.secondary) }
                                VStack(spacing: 8) {
                                    ForEach(Array(value.items.enumerated()), id: \.element.id) { index, account in
                                        if sorting {
                                            orderRow(account, index: index, count: value.items.count)
                                        } else {
                                            accountRow(account, index: index, palette: palette)
                                        }
                                    }
                                }
                            }
                        }
                    } else if resource.loading {
                        LedgerLoadingView()
                    }
                    if let error = resource.error {
                        LedgerErrorView(message: error, showingPrevious: resource.value != nil) { Task { await load() } }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("账户")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if sorting || (resource.value?.items.count ?? 0) > 1 {
                    Button(sorting ? "完成" : "排序") {
                        moveError = nil
                        sorting.toggle()
                    }.disabled(moving)
                }
                if !sorting {
                    Button { creating = true } label: { Label("新增账户", systemImage: "plus") }
                        .accessibilityIdentifier("accounts.add")
                }
            }
        }
        // Keep the detail open when paying off the balance removes the reminder.
        .navigationDestination(item: $selectedCardID) { id in
            LedgerCreditCardView(api: api, accountID: id).id(api.identity)
        }
        .sheet(isPresented: $creating) { LedgerAccountEditor(api: api) }
        .onChange(of: phase) { _, next in
            if next == .active { Task { await load() } }
        }
        .task { await load() }
        .refreshable { await load() }
        .onReceive(api.$ledgerRevision.dropFirst()) { _ in Task { await load() } }
    }

    private func accountRow(_ account: LedgerAccountBalance, index: Int, palette: AppThemePalette) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        let symbol = account.icon?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? account.icon! : "creditcard.fill"
        let symbolColor = LedgerCategoryVisuals.color(
            hexInt: account.color ?? 0, fallbackIndex: index, palette: palette,
        )
        return NavigationLink {
            accountDetail(account)
        } label: {
            HStack(spacing: 10) {
                LedgerSymbol(name: symbol, color: symbolColor)
                layout {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.name).font(.subheadline.weight(.semibold))
                        Text(LedgerFormat.accountType(account.type) + (account.disabled == true ? " · 已停用" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(LedgerFormat.wrappingMoney(account.balanceCents))
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .monospacedDigit().minimumScaleFactor(0.8)
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.primary)
            .padding(10)
            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
    }

    private func orderRow(_ account: LedgerAccountBalance, index: Int, count: Int) -> some View {
        HStack {
            Text(account.name).frame(maxWidth: .infinity, alignment: .leading)
            ForEach([-1, 1], id: \.self) { direction in
                Button {
                    move(account, direction: direction)
                } label: {
                    Image(systemName: direction < 0 ? "arrow.up" : "arrow.down")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel((direction < 0 ? "上移" : "下移") + account.name)
                .disabled(moving || resource.loading || resource.error != nil || !(0..<count).contains(index + direction))
            }
        }
    }

    private func move(_ account: LedgerAccountBalance, direction: Int) {
        guard !moving else { return }
        moving = true
        moveError = nil
        Task {
            defer { moving = false }
            do {
                let path = "/accounts/" + LedgerURL.segment(account.id) + "/move"
                let _: LedgerPage<LedgerAccount> = try await api.request(path, method: "POST", body: .object(["dir": .integer(Int64(direction))]))
                api.notifyLedgerChanged()
            } catch {
                moveError = "请核对账户顺序。" + error.localizedDescription
                await load()
            }
        }
    }

    private func accountDetail(_ account: LedgerAccountBalance) -> some View {
        LedgerLiveDetail(api: api, initial: account, metadata: .empty, source: .list("/accounts/balances"), needsMetadata: false) { account, _ in
            let palette = preset.palette(for: colorScheme)
            ScrollView {
                VStack(spacing: 16) {
                    LedgerCard {
                        HStack {
                            Text(LedgerFormat.accountType(account.type))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            StatusBadgePill(title: "当前余额", color: palette.accent)
                        }
                        RollingMoneyText(
                            text: LedgerFormat.money(account.balanceCents),
                            font: .system(size: 30, weight: .bold, design: .rounded),
                            color: .primary
                        )
                    }
                    if account.type == 2 {
                        NavigationLink {
                            LedgerCreditCardView(api: api, accountID: account.id).id(api.identity)
                        } label: {
                            LedgerCard {
                                Label("信用卡账单与还款", systemImage: "creditcard")
                                    .font(.headline)
                                Text("查看已出账、未出账和还款日，设置提醒。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                    }
                    LedgerAccountActions(api: api, account: account,
                                         usableCount: resource.value?.items.filter { $0.disabled != true }.count ?? 0)
                        .id(account.updatedAt)
                    LedgerCard {
                        LedgerSectionHeading(title: "余额构成")
                        LedgerFieldRow(title: "初始余额", value: LedgerFormat.money(account.initialBalanceCents))
                        LedgerFieldRow(title: "账单收入（含退款）", value: LedgerFormat.money(account.incomeCents))
                        LedgerFieldRow(title: "工资收入", value: LedgerFormat.money(account.salaryCents))
                        LedgerFieldRow(title: "账单支出", value: LedgerFormat.money(account.expenseCents))
                        LedgerFieldRow(title: "转入", value: LedgerFormat.money(account.transferInCents))
                        LedgerFieldRow(title: "转出", value: LedgerFormat.money(account.transferOutCents))
                        if let cash = account.investmentCashCents {
                            LedgerFieldRow(title: "投资现金净流入", value: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(cash))
                        }
                        if let principal = account.loanPrincipalCents {
                            LedgerFieldRow(title: "借款本金净流入", value: privacy.isBalanceHidden ? "••••" : LedgerFormat.money(principal))
                        }
                        if let adjustment = account.adjustmentCents, adjustment != 0 {
                            LedgerFieldRow(title: "对账调整", value: LedgerFormat.money(adjustment))
                        }
                    }
                    LedgerAccountReconciliationView(api: api, account: account)
                    LedgerCard {
                        NavigationLink {
                            BillsView(api: api, initialQuery: LedgerBillQuery(accountId: account.id))
                        } label: {
                            HStack {
                                Text("查看账户账单")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                                Spacer()
                                Image(systemName: "arrow.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.readableTint(palette.accent, on: palette.accentSoft, minimumContrast: 4.5))
                            }
                            .padding(12)
                            .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                        Text("转账仅改变账户余额，不计为收入或支出。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(18)
            }
            .background(palette.canvas)
            .jizhangSoftScrollEdge()
            .navigationTitle(account.name)
            .navigationBarTitleDisplayMode(.inline)
        }.background(preset.palette(for: colorScheme).canvas)
    }

    private func load() async {
        await resource.load { try await api.request("/accounts/balances") }
        guard !Task.isCancelled, !resource.loading else { return }
        guard resource.error == nil, resource.value?.items.contains(where: { $0.type == 2 }) == true else {
            creditCards.clear()
            return
        }
        await creditCards.load { try await LedgerCreditCards.load(api: api) }
    }
}
