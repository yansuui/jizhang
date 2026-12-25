import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

@MainActor struct NativeItemPhotoView: View {
    @StateObject private var store: NativeItemPhotoStore
    let cutout: Bool
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var removing = false
    @State private var saving = false
    @State private var fileError: String?
    @State private var refresh = UUID()
    @State private var pickingTask: Task<Void, Never>?
    @State private var photoSelectionTicket: UUID?
    @State private var fileSelectionTicket: UUID?
    @Environment(\.recordJizhangNativeResult) private var recordResult
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    private var palette: AppThemePalette { preset.palette(for: colorScheme) }

    init(api: APIClient, itemID: String, cutout: Bool) {
        _store = StateObject(wrappedValue: NativeWorkspaceSessions.photo(api, itemID: itemID)); self.cutout = cutout
    }

    var body: some View {
        List {
            Group {
                Section("当前照片") {
                    if let image = store.existing { photo(image) }
                    else { Label("尚未保存照片", systemImage: "photo").foregroundStyle(.secondary) }
                    HStack(spacing: 16) {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Label("从照片选择", systemImage: "photo.on.rectangle")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                        Button {
                            guard let ticket = store.beginSelection() else { return }
                            fileSelectionTicket = ticket; fileError = nil; pickingFile = true
                        } label: {
                            Text("选择文件").frame(minWidth: 80, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                    }.disabled(!store.canChoosePhoto)
                    Text("照片会在设备上压缩并去除元数据，核对后再保存。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if store.existing != nil {
                        Button("移除当前照片", role: .destructive) {
                            guard !store.locked else { return }; removing = true
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                        .frame(minHeight: 44).disabled(store.locked)
                    }
                }
                if let draft = store.draft {
                    Section("待保存预览") {
                        photo(draft.image)
                        Text("\(draft.bytes.count / 1_024) KiB · \(draft.mimeType)").font(.caption).foregroundStyle(.secondary)
                        Button("确认保存这张照片") {
                            guard !store.locked else { return }; saving = true
                        }.buttonStyle(.jizhangProminentCompact).disabled(store.locked)
                        Button("生成抠图候选") { Task { await store.startCutout() } }
                            .buttonStyle(.borderless).frame(minHeight: 44).disabled(store.locked || store.running)
                        Text("生成候选只处理图片，选中并确认保存后才会替换物品照片。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if cutout {
                    Section { Text("先选择一张照片，再生成抠图候选。").foregroundStyle(.secondary) }
                }
                if let jobID = store.jobID {
                    Section("抠图任务") {
                        Text(jobTitle)
                        if store.running { ProgressView().controlSize(.small) }
                        Button("刷新进度") { Task { await store.refreshJob(); refresh = UUID() } }
                            .buttonStyle(.borderless).frame(minHeight: 44).disabled(store.locked)
                        if store.running || store.job["state"].stringValue == "ready" {
                            Button(store.running ? "取消抠图" : "清理候选", role: .destructive) { Task { await store.cancelJob() } }
                                .buttonStyle(.borderless).frame(minHeight: 44).disabled(store.locked)
                                .foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                        }
                        ForEach(store.job["candidates"].arrayValue ?? [], id: \.candidateIdentity) { candidate in
                            if let id = candidate["id"].stringValue {
                                VStack(alignment: .leading, spacing: 9) {
                                    NativeCandidateImage(api: store.api, jobID: jobID, candidateID: id)
                                    Button("选择此候选") { Task { await store.chooseCandidate(id) } }
                                        .buttonStyle(.borderless).frame(minHeight: 44)
                                        .disabled(store.locked || store.job["state"].stringValue != "ready")
                                }.padding(.vertical, 6)
                            }
                        }
                    }
                }
                if store.locked { ProgressView(store.selectionPending ? "正在读取所选照片…" : "正在处理…") }
                if let notice = store.notice {
                    Text(notice).font(.footnote).foregroundStyle(palette.readableTint(palette.incomeTint, minimumContrast: 4.5))
                }
                if let error = store.error ?? fileError {
                    Text(error).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5))
                }
            }
            .jizhangThemedRow()
            .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }
        .jizhangThemedList()
        .navigationTitle(cutout ? "物品抠图" : "物品照片")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.completionReference) { _, reference in if let reference { recordResult?(reference) } }
        .task { await store.load() }
        .task(id: (store.jobID ?? "") + refresh.uuidString) { await store.observe() }
        .onChange(of: selectedPhoto) { _, item in readPhoto(item) }
        .onDisappear {
            pickingTask?.cancel(); pickingTask = nil
            if let ticket = photoSelectionTicket { store.finishSelection(ticket, data: nil) }
            if let ticket = fileSelectionTicket { store.finishSelection(ticket, data: nil) }
            photoSelectionTicket = nil; fileSelectionTicket = nil
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            guard let ticket = fileSelectionTicket else { return }
            fileSelectionTicket = nil; pickingFile = false
            defer { store.finishSelection(ticket, data: nil) }
            do {
                guard let url = try result.get().first else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= 20 * 1_024 * 1_024 else { throw NativeDataError.invalidFile }
                store.finishSelection(ticket, data: try Data(contentsOf: url))
                fileError = nil
            } catch {
                if (error as NSError).code != NSUserCancelledError { fileError = error.localizedDescription }
            }
        } onCancellation: {
            if let ticket = fileSelectionTicket { store.finishSelection(ticket, data: nil) }
            fileSelectionTicket = nil
        }
        .confirmationDialog("替换物品照片？", isPresented: $saving, titleVisibility: .visible) {
            Button("确认保存") { Task { await store.save() } }.disabled(store.locked)
            Button("取消", role: .cancel) {}
        } message: { Text("只改变当前物品的照片，不会修改购入或售出账单。") }
        .confirmationDialog("移除物品照片？", isPresented: $removing, titleVisibility: .visible) {
            Button("确认移除", role: .destructive) { Task { await store.remove() } }.disabled(store.locked)
            Button("取消", role: .cancel) {}
        }
    }

    private func readPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        guard let ticket = store.beginSelection() else { selectedPhoto = nil; return }
        photoSelectionTicket = ticket; fileError = nil
        pickingTask = Task {
            defer {
                store.finishSelection(ticket, data: nil)
                if photoSelectionTicket == ticket {
                    photoSelectionTicket = nil; selectedPhoto = nil; pickingTask = nil
                }
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw NativeDataError.invalidFile }
                try Task.checkCancellation()
                store.finishSelection(ticket, data: data)
            } catch {
                if !Task.isCancelled { fileError = "无法读取所选照片，请重新选择。" }
            }
        }
    }

    private var jobTitle: String {
        switch store.job["state"].stringValue {
        case "queued": return "已排队"
        case "running": return "正在生成候选"
        case "ready": return "候选已就绪"
        case "cancelled": return "已取消"
        case "failed": return "处理未完成，请重新选择照片后显式重试。"
        default: return "正在读取进度"
        }
    }

    private func photo(_ image: UIImage) -> some View {
        Image(uiImage: image).resizable().scaledToFit()
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 280)
            .padding(12)
            .background { ItemPhotoCheckerboardStage() }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.cardBorder, lineWidth: 0.75))
    }
}

/// Subtle two-tone stage reveals alpha without making transparent cutouts look missing.
struct ItemPhotoCheckerboardStage: View {
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.elevatedRow))
            let edge: CGFloat = 12
            let square = palette.isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
            for row in 0..<Int(ceil(size.height / edge)) {
                for column in 0..<Int(ceil(size.width / edge)) where (row + column).isMultiple(of: 2) {
                    let rect = CGRect(x: CGFloat(column) * edge, y: CGFloat(row) * edge, width: edge, height: edge)
                    context.fill(Path(rect), with: .color(square))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private extension JSONValue {
    var candidateIdentity: String { self["id"].stringValue ?? "" }
}

@MainActor private struct NativeCandidateImage: View {
    let api: APIClient
    let jobID: String
    let candidateID: String
    @State private var image: UIImage?
    @State private var error = false
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180) }
            else if error { Label("预览暂时无法读取，可重试选择候选。", systemImage: "photo.badge.exclamationmark")
                .foregroundStyle(palette.readableTint(palette.warningTint, minimumContrast: 4.5)) }
            else { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, minHeight: 100)
        .padding(10)
        .background { ItemPhotoCheckerboardStage() }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: api.identity.uuidString + ":" + jobID + ":" + candidateID) {
            image = nil; error = false
            do {
                let result = try await api.binary("/items/cutouts/" + LedgerURL.segment(jobID) + "/candidates/" +
                    LedgerURL.segment(candidateID) + "/preview", accept: "image/webp", maximumBytes: 2 * 1_024 * 1_024)
                try Task.checkCancellation()
                guard result.mimeType == "image/webp", let value = UIImage(data: result.data) else { throw NativeDataError.invalidResponse }
                image = value
            } catch { if !Task.isCancelled { self.error = true } }
        }
    }
}

@MainActor struct NativePhotoItemChooser: View {
    let api: APIClient
    let cutout: Bool
    @StateObject private var store = LedgerReadListStore<LedgerItem>()
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        List {
            Group {
                Text("请选择要管理照片的物品。").font(.footnote).foregroundStyle(.secondary)
                ForEach(store.items) { item in
                    NavigationLink(item.name) { NativeItemPhotoView(api: api, itemID: item.id, cutout: cutout) }
                }
                if store.loading { ProgressView() }
                if store.hasLoaded && store.items.isEmpty { Text("暂无物品，请先添加物品。").foregroundStyle(.secondary) }
                if let error = store.error { Text(error).foregroundStyle(palette.readableTint(palette.expenseTint, minimumContrast: 4.5)) }
                if store.hasMore {
                    Button("加载更多") { Task { await store.next(api: api, path: "/items") } }
                        .buttonStyle(.borderless).disabled(store.loading || store.loadingMore)
                }
            }.jizhangThemedRow()
                .tint(palette.readableTint(palette.accent, minimumContrast: 4.5))
        }.jizhangThemedList().navigationTitle("选择物品")
            .navigationBarTitleDisplayMode(.inline)
            .task { await store.reload(api: api, path: "/items", paginated: true, needsMetadata: false) }
    }
}
