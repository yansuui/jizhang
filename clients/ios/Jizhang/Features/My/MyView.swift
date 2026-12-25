import SwiftUI
import Combine

@MainActor struct MyView: View {
    let api: APIClient
    let user: AuthenticatedUser
    let onLogout: () -> Void
    @State private var confirmingLogout = false
    @ObservedObject private var themeStore = ThemeStore.shared
    @ObservedObject private var styleStore = BookkeepingStyleStore.shared

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 44, subtitle: "个性化主题、账本资料与数据工具。")

                VStack(alignment: .leading, spacing: 16) {
                    profileHeroCard(palette: palette)
                        .staggeredAppear(index: 0)

                    menuGroup(title: "AI 助手", palette: palette) {
                        NavigationLink { ProviderSettingsView(api: api) } label: {
                            menuRow("AI 配置", subtitle: "服务地址、密钥与模型", symbol: "sparkles", color: palette.chartPalette[0], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { DailyReminderSettingsView() } label: {
                            menuRow("每日提醒", subtitle: "记账与复盘时间", symbol: "bell.fill", color: palette.chartPalette[1], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { NativePasswordView(api: api, onLogout: onLogout) } label: {
                            menuRow("修改密码", symbol: "key.fill", color: palette.chartPalette[2], palette: palette)
                        }
                    }
                    .staggeredAppear(index: 1)

                    if user.canManageInvitations {
                        menuGroup(title: "账号管理", palette: palette) {
                            NavigationLink { InvitationManagementView(api: api, user: user) } label: {
                                menuRow("邀请码管理", subtitle: "邀请新用户，账本各自独立", symbol: "person.badge.plus", color: palette.accent, palette: palette)
                            }
                        }.staggeredAppear(index: 2)
                    }

                    menuGroup(title: "账本资料", palette: palette) {
                        NavigationLink { LedgerAccountsView(api: api) } label: {
                            menuRow("账户", subtitle: "余额与资金流向", symbol: "creditcard.fill", color: palette.chartPalette[0], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerCategoriesView(api: api) } label: {
                            menuRow("分类", subtitle: "收入与支出分类", symbol: "square.grid.2x2.fill", color: palette.chartPalette[1], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerTagsView(api: api) } label: {
                            menuRow("标签", subtitle: "记录分类，可查关联账单", symbol: "tag.fill", color: palette.chartPalette[2], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerStatisticsView(api: api) } label: {
                            menuRow("收支统计", subtitle: "趋势与分类占比", symbol: "chart.bar.xaxis", color: palette.chartPalette[3], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerItemsView(api: api) } label: {
                            menuRow("物品", subtitle: "持有状态、日均成本与贴纸柜", symbol: "shippingbox.fill", color: palette.chartPalette[4], palette: palette)
                        }
                    }
                    .staggeredAppear(index: 3)

                    menuGroup(title: "计划与记录", palette: palette) {
                        NavigationLink { LedgerSalariesView(api: api) } label: {
                            menuRow("工资记录", symbol: "banknote.fill", color: palette.incomeTint, palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerRecurringView(api: api) } label: {
                            menuRow("周期账单", symbol: "repeat", color: palette.chartPalette[2], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerPendingView(api: api) } label: {
                            menuRow("待确认账单", symbol: "clock.fill", color: palette.warningTint, palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerTransfersView(api: api) } label: {
                            menuRow("账户转账", symbol: "arrow.left.arrow.right", color: palette.chartPalette[4], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { LedgerTrashView(api: api) } label: {
                            menuRow("回收站", symbol: "trash.fill", color: palette.expenseTint, palette: palette)
                        }
                    }
                    .staggeredAppear(index: 4)

                    menuGroup(
                        title: "数据管理",
                        footer: "可通过 AI 对话查询和准备修改，确认后执行。文件与照片在专用页面核对。",
                        palette: palette
                    ) {
                        NavigationLink { NativeCSVImportView(api: api) } label: {
                            menuRow("导入账本 CSV", symbol: "square.and.arrow.down", color: palette.chartPalette[0], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { NativeBatchImportView(api: api, conversationID: nil, batchID: nil) } label: {
                            menuRow("微信 / 支付宝导入", subtitle: "多文件融合与审核", symbol: "doc.on.doc.fill", color: palette.chartPalette[2], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { BillImageImportView(api: api) } label: {
                            menuRow("图片识账", subtitle: "微信 / 支付宝 / 银行卡多图识别", symbol: "doc.text.viewfinder", color: palette.chartPalette[3], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { NativeExportView(api: api) } label: {
                            menuRow("导出账本", symbol: "square.and.arrow.up", color: palette.chartPalette[1], palette: palette)
                        }
                        Divider().overlay(palette.cardBorder).padding(.leading, 60)
                        NavigationLink { NativeBackupView(api: api) } label: {
                            menuRow("备份", symbol: "externaldrive.fill", color: palette.chartPalette[4], palette: palette)
                        }
                    }
                    .staggeredAppear(index: 5)

                    menuGroup(title: "手机", palette: palette) {
                        NavigationLink { LedgerWidgetStatusView(api: api, userID: user.id ?? "") } label: {
                            menuRow("桌面小组件", subtitle: "余额与四用途金额", symbol: "rectangle.3.group.fill", color: palette.accent, palette: palette)
                        }
                    }.staggeredAppear(index: 6)

                    Button(role: .destructive) { confirmingLogout = true } label: {
                        Text("退出登录")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .strokeBorder(palette.expenseTint.opacity(0.22), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                    .staggeredAppear(index: 7)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
                .zIndex(1)
            }
        }
        .coordinateSpace(name: AtmosphericHeaderBackdrop.coordinateSpaceName)
        .background(palette.canvas)
        .jizhangSoftScrollEdge()
        .navigationTitle("我的")
        .confirmationDialog("退出当前账本？", isPresented: $confirmingLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive, action: onLogout)
            Button("取消", role: .cancel) {}
        } message: { Text("服务器上的账本和对话会保留。") }
    }

    private func profileHeroCard(palette: AppThemePalette) -> some View {
        HeroOverviewCard {
            HStack(spacing: 14) {
                LedgerSymbol(name: "person.crop.circle.fill", color: palette.accent)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(user.username)
                            .font(.title3.weight(.bold))
                        if user.canManageInvitations {
                            StatusBadgePill(title: "管理员", color: palette.accent)
                        }
                    }
                    Text(api.baseURL.host ?? "已连接记账服务")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }

            Divider().opacity(0.6)

            NavigationLink { ThemeSettingsView(theme: themeStore) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "paintpalette.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.readableTint(palette.accent, on: palette.elevatedRow, minimumContrast: 4.5))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("主题与外观")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(themeStore.preset.displayName) · \(themeStore.appearance.title)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        ForEach(Array(palette.chartPalette.prefix(4).enumerated()), id: \.offset) { _, color in
                            Circle().fill(color).frame(width: 10, height: 10)
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(SpringCardButtonStyle(scale: 0.98))

            NavigationLink { BookkeepingStyleSettingsView(store: styleStore) } label: {
                HStack(spacing: 12) {
                    Image(systemName: styleStore.style.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.readableTint(palette.chartPalette[1], on: palette.elevatedRow, minimumContrast: 4.5))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("记账界面风格")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(styleStore.style.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusBadgePill(title: styleStore.style == .keypad ? "键盘" : "卡片", color: palette.accent)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(SpringCardButtonStyle(scale: 0.98))
        }
    }

    private func menuGroup<Content: View>(
        title: String,
        footer: String? = nil,
        palette: AppThemePalette,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            VStack(spacing: 0) {
                content()
            }
            .buttonStyle(SpringCardButtonStyle(scale: 0.98))
            .padding(10)
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(palette.isDark ? 0.20 : 0.04), radius: 12, y: 5)
            if let footer {
                Text(footer)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
        }
    }

    private func menuRow(_ title: String, subtitle: String? = nil, symbol: String, color: Color, palette: AppThemePalette) -> some View {
        HStack(spacing: 12) {
            LedgerSymbol(name: symbol, color: color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

@MainActor struct LedgerAccountsView: View {
    let api: APIClient
    @StateObject private var resource = LedgerResource<LedgerBalances>()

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

                        if value.items.isEmpty {
                            LedgerEmptyView(title: "暂无账户", symbol: "creditcard")
                        } else {
                            LedgerCard {
                                LedgerSectionHeading(title: "全部账户")
                                VStack(spacing: 8) {
                                    ForEach(Array(value.items.enumerated()), id: \.element.id) { index, account in
                                        NavigationLink {
                                            accountDetail(account)
                                        } label: {
                                            HStack(spacing: 12) {
                                                LedgerSymbol(
                                                    name: "creditcard.fill",
                                                    color: AccountBrandColor.color(name: account.name, type: account.type, fallbackIndex: index, palette: palette)
                                                )
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(account.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                                    Text(LedgerFormat.accountType(account.type)).font(.caption).foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                Text(LedgerFormat.money(account.balanceCents))
                                                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                                                    .monospacedDigit()
                                                    .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                                                    .foregroundStyle(.primary)
                                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                                            }
                                            .padding(10)
                                            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        }
                                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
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
        .task { await load() }
        .refreshable { await load() }
        .onReceive(api.$ledgerRevision.dropFirst()) { _ in Task { await load() } }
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
                    LedgerCard {
                        LedgerSectionHeading(title: "余额构成")
                        LedgerFieldRow(title: "初始余额", value: LedgerFormat.money(account.initialBalanceCents))
                        LedgerFieldRow(title: "账单收入（含退款）", value: LedgerFormat.money(account.incomeCents))
                        LedgerFieldRow(title: "工资收入", value: LedgerFormat.money(account.salaryCents))
                        LedgerFieldRow(title: "账单支出", value: LedgerFormat.money(account.expenseCents))
                        LedgerFieldRow(title: "转入", value: LedgerFormat.money(account.transferInCents))
                        LedgerFieldRow(title: "转出", value: LedgerFormat.money(account.transferOutCents))
                    }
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

    private func load() async { await resource.load { try await api.request("/accounts/balances") } }
}
