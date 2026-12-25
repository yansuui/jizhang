import SwiftUI
import Combine
import UIKit

/// Session-isolated in-memory cache for authenticated item photos and cutouts.
@MainActor final class ItemThumbnailCache: ObservableObject {
    static let shared = ItemThumbnailCache()

    private let cache: NSCache<NSString, UIImage> = {
        let store = NSCache<NSString, UIImage>()
        store.countLimit = 60
        return store
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var misses: Set<String> = []
    private var generation = 0

    nonisolated static func cacheKey(apiIdentity: UUID, itemID: String, updatedAt: Int64) -> String {
        "\(apiIdentity.uuidString):\(itemID):\(updatedAt)"
    }

    func clear() {
        generation &+= 1
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        cache.removeAllObjects()
        misses.removeAll()
    }

    func image(for item: LedgerItem, apiIdentity: UUID) -> UIImage? {
        guard item.photoUrl != nil else { return nil }
        let key = Self.cacheKey(apiIdentity: apiIdentity, itemID: item.id, updatedAt: item.updatedAt)
        return cache.object(forKey: key as NSString)
    }

    func loadIfNeeded(item: LedgerItem, api: APIClient) async { _ = await loadImage(item: item, api: api) }

    /// Returns one row's image instead of publishing a list-wide refresh for every thumbnail.
    func loadImage(item: LedgerItem, api: APIClient) async -> UIImage? {
        guard item.photoUrl != nil else { return nil }
        let key = Self.cacheKey(apiIdentity: api.identity, itemID: item.id, updatedAt: item.updatedAt)
        if let image = cache.object(forKey: key as NSString) { return image }
        if misses.contains(key) { return nil }
        let ticket = generation
        if let pending = inFlight[key] {
            let image = await pending.value
            return generation == ticket ? image : nil
        }
        let request = Task<UIImage?, Never> { [self] in
            do {
                let response = try await api.binary("/items/" + LedgerURL.segment(item.id) + "/photo",
                                                    accept: "image/*", maximumBytes: 2 * 1_024 * 1_024)
                guard !Task.isCancelled, generation == ticket else { return nil }
                guard ["image/png", "image/jpeg", "image/webp"].contains(response.mimeType),
                      let image = UIImage(data: response.data) else {
                    misses.insert(key); return nil
                }
                cache.setObject(image, forKey: key as NSString)
                return image
            } catch {
                if !Task.isCancelled, generation == ticket, let failure = error as? APIError, failure.status == 404 {
                    misses.insert(key)
                }
                return nil
            }
        }
        inFlight[key] = request
        let image = await request.value
        if generation == ticket { inFlight.removeValue(forKey: key) }
        return generation == ticket ? image : nil
    }
}

@MainActor struct LedgerItemsView: View {
    let api: APIClient
    @StateObject private var summary = LedgerResource<LedgerItemSummary>()
    @StateObject private var store = LedgerReadListStore<LedgerItem>()

    @State private var statusFilter: ItemFilter = .all
    @State private var displayMode: DisplayMode = .grid
    @Namespace private var modeNamespace

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum ItemFilter: String, Hashable, CaseIterable {
        case all, active, idle, sold, retired
        var title: String {
            switch self {
            case .all: return "全部"
            case .active: return "在用"
            case .idle: return "闲置"
            case .sold: return "已售"
            case .retired: return "退役"
            }
        }
        func matches(_ status: LedgerItem.Status) -> Bool {
            switch self {
            case .all: return true
            case .active: return status == .active
            case .idle: return status == .idle
            case .sold: return status == .sold
            case .retired: return status == .retired
            }
        }
    }

    private enum DisplayMode: String, Hashable {
        case grid
        case stickers
    }

    private var filteredItems: [LedgerItem] {
        store.items.filter { statusFilter.matches($0.status) }
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 44, subtitle: "算清日均成本，让每件物品心中有数。")

                VStack(alignment: .leading, spacing: 16) {
                    overviewSection(palette: palette)
                        .staggeredAppear(index: 0)

                    controlsRow(palette: palette)

                    if store.loading && !store.hasLoaded {
                        LedgerLoadingView(title: "正在读取物品清单…")
                    }
                    if let error = store.error {
                        LedgerErrorView(message: error, showingPrevious: store.hasLoaded) { Task { await loadList() } }
                    }
                    if store.hasLoaded && filteredItems.isEmpty && !store.loading {
                        LedgerEmptyView(
                                title: store.items.isEmpty ? "暂无物品" : "该状态下暂无物品",
                                message: store.items.isEmpty ? "记录拥有的数码、装备或好物，即可查看日均成本。" : "可以切换上方状态标签查看其它物品。",
                                symbol: "shippingbox"
                        )
                    } else if !filteredItems.isEmpty {
                        Group {
                            switch displayMode {
                            case .grid:
                                itemCardGrid(palette: palette)
                            case .stickers:
                                stickerShowcaseGrid(palette: palette)
                            }
                        }
                        .animation(AppMotion.resolve(AppMotion.smooth, reduceMotion: reduceMotion), value: displayMode)
                        .animation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion), value: statusFilter)
                    }

                    if store.hasMore {
                        Button { Task { await store.next(api: api, path: "/items") } } label: {
                            HStack(spacing: 8) {
                                if store.loadingMore { ProgressView().controlSize(.small) }
                                Text(store.loadingMore ? "加载中…" : "加载更多物品")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(palette.cardSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.cardBorder, lineWidth: 0.75))
                        }
                        .buttonStyle(SpringCardButtonStyle(scale: 0.97))
                        .disabled(store.loading || store.loadingMore)
                    }
                    if store.hasLoaded, let total = store.total {
                        Text("已显示 \(store.items.count) / \(total) 件")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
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
        .navigationTitle("物品")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadSummary() }
        .task { await loadList() }
        .refreshable { await loadSummary(); await loadList() }
        .onReceive(api.$ledgerRevision.dropFirst()) { _ in
            Task { await loadSummary(); await loadList() }
        }
    }

    @ViewBuilder
    private func overviewSection(palette: AppThemePalette) -> some View {
        if let value = summary.value {
            let totalCount = Double(max(1, value.totalItems))
            HeroOverviewCard {
                HStack {
                    Text("物品资产总览")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    StatusBadgePill(title: "共 \(value.totalItems) 件", color: palette.accent)
                }

                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("累计购入金额").font(.caption).foregroundStyle(.secondary)
                        RollingMoneyText(
                            text: LedgerFormat.money(value.cumulativePurchaseCents),
                            font: .system(.title2, design: .rounded).weight(.bold),
                            color: .primary,
                            minimumScaleFactor: 0.75
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("当前每日成本").font(.caption).foregroundStyle(.secondary)
                        RollingMoneyText(
                            text: LedgerFormat.money(value.currentDailyCostCents) + "/天",
                            font: .system(.title2, design: .rounded).weight(.bold),
                            color: palette.readableTint(palette.accent, minimumContrast: 4.5),
                            minimumScaleFactor: 0.75
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider().opacity(0.6)

                HStack(spacing: 10) {
                    statusColumn(title: "在用", count: value.activeItems, total: totalCount, color: palette.itemStatusColor(.active))
                    statusColumn(title: "闲置", count: value.idleItems, total: totalCount, color: palette.itemStatusColor(.idle))
                    statusColumn(title: "售出", count: value.soldItems, total: totalCount, color: palette.itemStatusColor(.sold))
                    statusColumn(title: "退役", count: value.retiredItems, total: totalCount, color: palette.itemStatusColor(.retired))
                }

                Text("购入金额是物品记录统计，不是账户资产。每日成本由服务端按已知价格和持有时间计算。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else if summary.loading {
            LedgerLoadingView(title: "正在读取物品概览…")
        }
        if let error = summary.error {
            LedgerErrorView(message: "物品概览：" + error, showingPrevious: summary.value != nil) { Task { await loadSummary() } }
        }
    }

    private func statusColumn(title: String, count: Int, total: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 3) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text("\(count)").font(.caption.weight(.bold)).monospacedDigit()
            }
            CursorProgressBar(progress: Double(count) / total, tint: color, height: 4.5, showCursor: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func controlsRow(palette: AppThemePalette) -> some View {
        HStack(alignment: .center, spacing: 10) {
            SlidingFilterBar(
                options: ItemFilter.allCases.map { SlidingFilterOption(value: $0, title: $0.title) },
                selection: $statusFilter,
                style: .underline,
                scrollable: true
            )

            JizhangGlassGroup(spacing: 4) {
                HStack(spacing: 4) {
                    modeButton(.grid, symbol: "square.grid.2x2.fill", label: "卡片视图", palette: palette)
                    modeButton(.stickers, symbol: "sparkles.rectangle.stack.fill", label: "贴纸陈列柜", palette: palette)
                }
                .padding(4)
                .jizhangGlassSurface(in: Capsule(), interactive: false)
            }
        }
    }

    private func modeButton(_ mode: DisplayMode, symbol: String, label: String, palette: AppThemePalette) -> some View {
        let active = displayMode == mode
        return Button {
            withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) {
                displayMode = mode
            }
        } label: {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? palette.pillActiveForeground : .secondary)
                .frame(width: 44, height: 44)
                .background {
                    if active {
                        Capsule()
                            .fill(palette.pillActiveBackground)
                            .matchedGeometryEffect(id: "item-mode", in: modeNamespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(SpringCardButtonStyle(scale: 0.96))
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func itemCardGrid(palette: AppThemePalette) -> some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(filteredItems) { item in
                NavigationLink {
                    LedgerItemDetailView(api: api, itemID: item.id, metadata: store.metadata)
                } label: {
                    itemGridCard(item, palette: palette)
                }
                .buttonStyle(SpringCardButtonStyle())
            }
        }
    }

    private func itemGridCard(_ item: LedgerItem, palette: AppThemePalette) -> some View {
        let statusColor = palette.itemStatusColor(item.status)
        let milestoneProgress = min(1.0, Double(max(0, item.heldDays)) / 365.0)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                ItemThumbnailView(api: api, item: item, size: 52, sticker: false)
                Spacer(minLength: 0)
            }
            StatusBadgePill(title: item.status.title, color: statusColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(item.purchasePriceCents.map { LedgerFormat.money($0) } ?? "价格未知")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
                Text("已持有 \(item.heldDays) 天").font(.caption2).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(item.dailyCostCents.map { LedgerFormat.money($0) + "/天" } ?? "成本未知")
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(palette.readableTint(palette.accent, minimumContrast: 4.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                CursorProgressBar(progress: milestoneProgress, tint: statusColor, height: 5.5, showCursor: true)

                Text(item.category.isEmpty ? "未分类" : item.category)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(palette.isDark ? 0.22 : 0.045), radius: 12, y: 5)
    }

    private func stickerShowcaseGrid(palette: AppThemePalette) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ]
        return LazyVGrid(columns: columns, spacing: 18) {
            ForEach(filteredItems) { item in
                NavigationLink {
                    LedgerItemDetailView(api: api, itemID: item.id, metadata: store.metadata)
                } label: {
                    stickerTile(item, palette: palette)
                }
                .buttonStyle(SpringCardButtonStyle(scale: 0.93))
            }
        }
        .padding(16)
        .background { ItemStickerCabinetStage().clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous)) }
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 0.75)
        )
    }

    private func stickerTile(_ item: LedgerItem, palette: AppThemePalette) -> some View {
        let statusColor = palette.itemStatusColor(item.status)
        return VStack(spacing: 8) {
            ItemThumbnailView(api: api, item: item, size: 78, sticker: true)
                .frame(height: 88)

            VStack(spacing: 2) {
                Text(item.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(item.status.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.readableTint(statusColor, on: palette.elevatedRow, minimumContrast: 4.5))
                Text(item.dailyCostCents.map { LedgerFormat.money($0) + "/天" } ?? "成本未知")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.readableTint(palette.accent, on: palette.elevatedRow, minimumContrast: 4.5))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 5)
            .padding(.vertical, 8)
            .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func loadSummary() async { await summary.load { try await api.request("/items/summary") } }
    private func loadList() async { await store.reload(api: api, path: "/items", paginated: true, needsMetadata: true) }
}

/// One view owns one thumbnail state. Cached/late images never invalidate the entire item grid.
@MainActor private struct ItemThumbnailView: View {
    let api: APIClient
    let item: LedgerItem
    let size: CGFloat
    let sticker: Bool
    @State private var image: UIImage?
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        Group {
            if let image {
                if sticker { StickerCutoutImage(image: image, size: size) }
                else {
                    Image(uiImage: image).resizable().scaledToFit().frame(width: size, height: size)
                        .background { ItemPhotoCheckerboardStage() }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            } else {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(palette.readableTint(palette.itemStatusColor(item.status), on: palette.elevatedRow, minimumContrast: 4.5))
                    .frame(width: size, height: size)
                    .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: sticker ? 20 : 12))
                    .overlay(RoundedRectangle(cornerRadius: sticker ? 20 : 12)
                        .strokeBorder(sticker ? Color.white.opacity(0.9) : palette.cardBorder, lineWidth: sticker ? 2.5 : 0.75))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: ItemThumbnailCache.cacheKey(apiIdentity: api.identity, itemID: item.id, updatedAt: item.updatedAt)) {
            image = ItemThumbnailCache.shared.image(for: item, apiIdentity: api.identity)
            let loaded = await ItemThumbnailCache.shared.loadImage(item: item, api: api)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

/// Neutral tinted layers contrast with white sticker edges in every light-theme cabinet.
private struct ItemStickerCabinetStage: View {
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ZStack {
            palette.cardSurface
            if !palette.isDark { Color.black.opacity(0.09) }
            LinearGradient(colors: [palette.accent.opacity(palette.isDark ? 0.09 : 0.10),
                                    Color.black.opacity(palette.isDark ? 0.20 : 0.10),
                                    palette.accentSoft], startPoint: .topLeading, endPoint: .bottomTrailing)
            RoundedRectangle(cornerRadius: 24).strokeBorder(Color.white.opacity(palette.isDark ? 0.06 : 0.30), lineWidth: 1)
                .padding(5)
        }.accessibilityHidden(true)
    }
}

/// Eight direct alpha silhouettes make a smooth edge without cascading four jagged shadows.
private struct StickerCutoutImage: View {
    let image: UIImage
    let size: CGFloat
    private let edgeOffsets: [CGSize] = [
        CGSize(width: 2.4, height: 0), CGSize(width: -2.4, height: 0),
        CGSize(width: 0, height: 2.4), CGSize(width: 0, height: -2.4),
        CGSize(width: 1.7, height: 1.7), CGSize(width: -1.7, height: 1.7),
        CGSize(width: 1.7, height: -1.7), CGSize(width: -1.7, height: -1.7)
    ]

    var body: some View {
        ZStack {
            ForEach(edgeOffsets.indices, id: \.self) { index in
                Image(uiImage: image).resizable().renderingMode(.template).scaledToFit()
                    .foregroundStyle(.white).frame(width: size, height: size)
                    .offset(edgeOffsets[index])
            }
            Image(uiImage: image).resizable().scaledToFit().frame(width: size, height: size)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.10), radius: 1.5, y: 1.5)
        .shadow(color: .black.opacity(0.09), radius: 5, y: 3)
    }
}

@MainActor private struct LedgerItemDetailView: View {
    let api: APIClient
    let itemID: String
    let metadata: LedgerMetadata
    @StateObject private var resource = LedgerResource<LedgerItem>()
    @State private var selectedBill: LedgerBillSelection?

    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        ScrollView {
            VStack(spacing: 0) {
                AtmosphericHeaderBackdrop(height: 18)

                VStack(alignment: .leading, spacing: 16) {
                    if let item = resource.value {
                        let statusColor = palette.itemStatusColor(item.status)
                        HeroOverviewCard {
                            VStack(spacing: 14) {
                                ItemThumbnailView(api: api, item: item, size: 132, sticker: true)
                                    .frame(maxWidth: .infinity, minHeight: 176)
                                    .background { ItemStickerCabinetStage() }
                                    .clipShape(RoundedRectangle(cornerRadius: 22))

                                VStack(spacing: 6) {
                                    Text(item.name).font(.title3.weight(.bold)).multilineTextAlignment(.center)
                                    StatusBadgePill(title: item.status.title, color: statusColor)
                                    RollingMoneyText(
                                        text: item.dailyCostCents.map { LedgerFormat.money($0) + "/天" } ?? "暂不可计算",
                                        font: .system(size: 30, weight: .bold, design: .rounded),
                                        color: palette.readableTint(palette.accent, minimumContrast: 4.5),
                                        minimumScaleFactor: 0.75
                                    )
                                    Text("总价：" + (item.purchasePriceCents.map { LedgerFormat.money($0) } ?? "未记录") + " · 已用 \(item.heldDays) 天")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }

                        LedgerCard {
                            LedgerSectionHeading(title: "持有与成本")
                            HStack(spacing: 12) {
                                LedgerMetric(title: "购入金额", value: item.purchasePriceCents.map { LedgerFormat.money($0) } ?? "未记录")
                                LedgerMetric(title: "持有天数", value: "\(item.heldDays) 天")
                                LedgerMetric(title: "净成本", value: item.netCostCents.map { LedgerFormat.money($0) } ?? "未知", tint: palette.readableTint(palette.accent, minimumContrast: 4.5))
                            }
                            CursorProgressBar(
                                progress: min(1.0, Double(max(0, item.heldDays)) / 365.0),
                                tint: statusColor,
                                height: 7,
                                showCursor: true
                            )
                            Divider().opacity(0.6)
                            LedgerFieldRow(title: "购入日期", value: LedgerFormat.date(item.purchaseDate))
                            if let date = item.closedDate {
                                LedgerFieldRow(title: "结束日期", value: LedgerFormat.date(date))
                            }
                            if let cents = item.salePriceCents {
                                LedgerFieldRow(title: "售出金额", value: LedgerFormat.money(cents))
                            }
                        }

                        LedgerCard {
                            LedgerSectionHeading(title: "物品档案")
                            LedgerFieldRow(title: "分类", value: item.category.isEmpty ? "未分类" : item.category)
                            if !item.brand.isEmpty { LedgerFieldRow(title: "品牌", value: item.brand) }
                            if !item.model.isEmpty { LedgerFieldRow(title: "型号", value: item.model) }
                            if !item.note.isEmpty { LedgerFieldRow(title: "备注", value: item.note) }
                        }

                        if item.purchaseTransactionId != nil || item.saleTransactionId != nil {
                            LedgerCard {
                                LedgerSectionHeading(title: "关联账单")
                                VStack(spacing: 8) {
                                    if let id = item.purchaseTransactionId {
                                        Button { selectedBill = LedgerBillSelection(id: id) } label: {
                                            detailActionRow(title: "查看购入账单", symbol: "doc.text.fill", color: palette.accent, palette: palette)
                                        }
                                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                                    }
                                    if let id = item.saleTransactionId {
                                        Button { selectedBill = LedgerBillSelection(id: id) } label: {
                                            detailActionRow(title: "查看售出账单", symbol: "banknote.fill", color: palette.chartPalette[2], palette: palette)
                                        }
                                        .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                                    }
                                }
                            }
                        }

                        LedgerCard {
                            LedgerSectionHeading(title: "物品照片与抠图")
                            VStack(spacing: 8) {
                                NavigationLink {
                                    NativeItemPhotoView(api: api, itemID: itemID, cutout: false)
                                } label: {
                                    detailActionRow(
                                        title: item.photoUrl == nil ? "添加物品照片" : "查看或更换照片",
                                        symbol: "photo.fill",
                                        color: palette.chartPalette[0],
                                        palette: palette
                                    )
                                }
                                .buttonStyle(SpringCardButtonStyle(scale: 0.98))

                                NavigationLink {
                                    NativeItemPhotoView(api: api, itemID: itemID, cutout: true)
                                } label: {
                                    detailActionRow(
                                        title: "生成 AI 贴纸抠图候选",
                                        symbol: "wand.and.stars",
                                        color: palette.chartPalette[3],
                                        palette: palette
                                    )
                                }
                                .buttonStyle(SpringCardButtonStyle(scale: 0.98))
                            }
                        }
                    } else if resource.loading {
                        LedgerLoadingView(title: "正在读取物品详情…")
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
        .navigationTitle("物品详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .onReceive(api.$ledgerRevision.dropFirst()) { _ in Task { await load() } }
        .sheet(item: $selectedBill) { bill in
            LedgerBillDetailSheet(api: api, transactionID: bill.id, metadata: metadata)
        }
    }

    private func detailActionRow(title: String, symbol: String, color: Color, palette: AppThemePalette) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.readableTint(color, on: palette.elevatedRow, minimumContrast: 4.5))
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(13)
        .background(palette.elevatedRow, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func load() async { await resource.load { try await api.request("/items/" + LedgerURL.segment(itemID)) } }
}
