import Foundation
import SwiftUI

/// One diagnostic step of a generation, as reported by the server trace endpoint.
///
/// The trace explains *where* a reply stopped: which tool ran, with which (summarised)
/// arguments, how long it took and whether it succeeded. It deliberately carries no model
/// reasoning and no ledger content, so it is safe to persist and display verbatim.
struct AssistantTraceEntry: Decodable, Identifiable, Equatable {
    let id: String
    let step: Int
    let kind: String
    let toolName: String?
    let argumentSummary: String?
    let status: String
    let startedAt: Int64
    let finishedAt: Int64?

    var isFailed: Bool { status == "failed" }
    var isRunning: Bool { status == "running" }

    /// Wall-clock duration of the step; nil while it is still running.
    var duration: Double? {
        guard let finishedAt, finishedAt >= startedAt else { return nil }
        return Double(finishedAt - startedAt) / 1_000
    }

    var title: String {
        switch kind {
        case "tool": return toolName ?? "工具调用"
        case "result": return "生成回复"
        case "error": return "生成失败"
        default: return "处理中"
        }
    }

    var systemImage: String {
        switch kind {
        case "tool": return "wrench.and.screwdriver"
        case "result": return "text.bubble"
        case "error": return "exclamationmark.triangle"
        default: return "ellipsis.circle"
        }
    }

    var statusLabel: String {
        if isRunning { return "进行中" }
        if isFailed { return "失败" }
        return duration.map { String(format: "%.1fs", $0) } ?? "完成"
    }

    /// Compact detail line: the argument summary, then the failure marker when applicable.
    var detail: String? {
        var parts: [String] = []
        if let argumentSummary, !argumentSummary.isEmpty { parts.append(argumentSummary) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct AssistantTraceItems: Decodable { let items: [AssistantTraceEntry] }

struct AssistantTraceDisclosureState: Equatable {
    private(set) var isExpanded = false
    private var autoExpandPending: Bool

    init(autoExpand: Bool = false) { autoExpandPending = autoExpand }

    mutating func receive(hasEntries: Bool, hasFailure: Bool) {
        guard hasEntries else { isExpanded = false; return }
        if autoExpandPending || hasFailure { isExpanded = true }
        autoExpandPending = false
    }

    mutating func toggle(hasEntries: Bool) {
        isExpanded = hasEntries ? !isExpanded : false
    }
}

/// Reads the diagnostic trace for one generation.
///
/// The trace is *diagnostic*: a failed request must never disturb the conversation, so this
/// store keeps its own error separate from the thread's notice and simply stops showing a
/// timeline it could not load.
@MainActor final class AssistantTraceStore: ObservableObject {
    let api: APIClient
    let conversationID: String
    let generationID: String
    @Published private(set) var entries: [AssistantTraceEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    private var ticket = UUID()

    init(api: APIClient, conversationID: String, generationID: String) {
        self.api = api
        self.conversationID = conversationID
        self.generationID = generationID
    }

    var isEmpty: Bool { entries.isEmpty }
    var hasFailure: Bool { entries.contains(where: \.isFailed) }

    @discardableResult func load() async -> Bool {
        let current = UUID()
        ticket = current
        loading = true
        defer { if ticket == current { loading = false } }
        do {
            let path = AssistantPath.conversation(conversationID)
                + "/generations/\(AssistantPath.segment(generationID))/trace"
            let response: AssistantTraceItems = try await api.request(path)
            guard ticket == current, !Task.isCancelled else { return false }
            entries = response.items
            loaded = true
            return true
        } catch {
            // Diagnostics are optional: keep whatever was already shown and stop loading.
            return false
        }
    }

    /// A bounded metadata read loop. It never retries a model request.
    func observe(active: Bool, interval: Duration = .seconds(2), maximumReads: Int = 120) async {
        var failures = 0
        for index in 0..<max(1, maximumReads) {
            guard !Task.isCancelled else { return }
            if await load() { failures = 0 } else { failures += 1 }
            guard active, failures < 3, index + 1 < maximumReads, !Task.isCancelled else { return }
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }
}

/// Collapsible execution trace shown under an assistant reply.
///
/// Collapsed by default so normal conversations stay clean; it opens automatically when a
/// step failed, which is exactly the moment the user needs to know where the reply stopped.
struct AssistantTraceView: View {
    @StateObject private var store: AssistantTraceStore
    @State private var disclosure: AssistantTraceDisclosureState
    private let active: Bool
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var expanded: Bool { disclosure.isExpanded && !store.isEmpty }

    init(api: APIClient, conversationID: String, generationID: String, autoExpand: Bool, active: Bool = false) {
        _store = StateObject(wrappedValue: AssistantTraceStore(
            api: api, conversationID: conversationID, generationID: generationID))
        _disclosure = State(initialValue: AssistantTraceDisclosureState(autoExpand: autoExpand))
        self.active = active
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        VStack(alignment: .leading, spacing: 8) {
          if store.isEmpty {
            Text(summary).font(.caption).foregroundStyle(.secondary)
          } else {
            Button {
                withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) {
                    disclosure.toggle(hasEntries: !store.isEmpty)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                    Text(summary).font(.caption.weight(.medium))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "收起执行步骤" : "展开执行步骤")
            .accessibilityValue(expanded ? "已展开" : "已收起")
          }

            if expanded {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(store.entries) { entry in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: entry.systemImage)
                                .font(.caption2)
                                .foregroundStyle(entry.isFailed ? palette.warningTint : Color.secondary)
                                .frame(width: 14, alignment: .center)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(entry.kind == "tool" ? entry.toolName.map(AssistantToolPresentation.title) ?? "工具调用" : entry.title).font(.caption.weight(.medium))
                                    Text(entry.statusLabel).font(.caption2)
                                        .foregroundStyle(entry.isFailed ? palette.warningTint : Color.secondary)
                                }
                                // Older servers stored arbitrary argument prefixes. Never
                                // publish those legacy values in the activity surface.
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.leading, 2)
                .transition(.opacity)
            }
        }
        .task(id: active) { await store.observe(active: active) }
        .onChange(of: store.entries, initial: true) { _, entries in
            disclosure.receive(hasEntries: !entries.isEmpty, hasFailure: entries.contains(where: \.isFailed))
        }
    }

    private var summary: String {
        if store.entries.isEmpty { return active ? "正在处理请求…" : (store.loading ? "正在读取执行步骤…" : "无执行步骤记录") }
        let failed = store.entries.filter(\.isFailed).count
        return failed > 0 ? "执行步骤 · \(store.entries.count) 步 · \(failed) 步失败"
                          : "执行步骤 · \(store.entries.count) 步"
    }
}
