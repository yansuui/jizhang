import Foundation
import SwiftUI

/// One diagnostic step of a generation, as reported by the server trace endpoint.
///
/// The trace explains *where* a reply stopped: which tool ran, with which (summarised)
/// arguments, how long it took and whether it succeeded. Only safe titles and states are
/// rendered. Argument summaries from older servers may contain private text.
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
        return (Double(finishedAt) - Double(startedAt)) / 1_000
    }

    var title: String {
        switch kind {
        case "thinking": return "AI 处理请求"
        case "tool": return toolName ?? "工具调用"
        case "result": return "生成回复"
        case "error": return "生成失败"
        default: return "处理中"
        }
    }

    var systemImage: String {
        switch kind {
        case "thinking": return "sparkles"
        case "tool": return "wrench.and.screwdriver"
        case "result": return "text.bubble"
        case "error": return "exclamationmark.triangle"
        default: return "ellipsis.circle"
        }
    }

    var displayTitle: String {
        kind == "tool" ? toolName.map(AssistantToolPresentation.title) ?? "工具调用" : title
    }

    func statusLabel(updating: Bool) -> String {
        isRunning && !updating ? "状态未确认" : statusLabel
    }

    var statusLabel: String {
        if isRunning { return "进行中" }
        if isFailed { return "失败" }
        guard status == "ok" else { return "状态未确认" }
        return duration.map { String(format: "%.1fs", $0) } ?? "完成"
    }

    /// Compact detail line: the argument summary, then the failure marker when applicable.
    var detail: String? {
        var parts: [String] = []
        if let argumentSummary, !argumentSummary.isEmpty { parts.append(argumentSummary) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct AssistantTraceItems: Decodable {
    let items: [AssistantTraceEntry]
    var generationStatus: AssistantGenerationStatus?
}

struct AssistantTraceDisclosureState: Equatable {
    private(set) var isExpanded = false
    private var autoExpandPending: Bool
    private var hadFailure = false

    init(autoExpand: Bool = false) { autoExpandPending = autoExpand }

    mutating func receive(hasEntries: Bool, hasFailure: Bool) {
        defer { hadFailure = hasFailure }
        guard hasEntries else { isExpanded = false; return }
        if autoExpandPending || (hasFailure && !hadFailure) { isExpanded = true }
        autoExpandPending = false
    }

    mutating func toggle(hasEntries: Bool) {
        isExpanded = hasEntries ? !isExpanded : false
    }
}

enum AssistantTracePause: Equatable {
    case unavailable, limit, incomplete

    var label: String {
        switch self {
        case .unavailable: return "执行步骤读取失败"
        case .limit: return "步骤自动更新已暂停"
        case .incomplete: return "部分步骤的最终状态未确认"
        }
    }
}

/// One observer per generation. Retries only repeat the metadata GET.
@MainActor final class AssistantTraceStore: ObservableObject {
    @Published private(set) var entries: [AssistantTraceEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published private(set) var retrying = false
    @Published private(set) var pause: AssistantTracePause?
    @Published private(set) var terminal: AssistantGenerationStatus?
    private var observation = UUID()
    private let read: @MainActor () async throws -> AssistantTraceItems

    init(read: @escaping @MainActor () async throws -> AssistantTraceItems) {
        self.read = read
    }

    convenience init(api: APIClient, conversationID: String, generationID: String) {
        let path = AssistantPath.conversation(conversationID)
            + "/generations/\(AssistantPath.segment(generationID))/trace"
        self.init { try await api.request(path) }
    }

    func observe(active: Bool, interval: Duration = .seconds(2), maximumReads: Int = 120,
                 finalInterval: Duration = .milliseconds(350)) async {
        guard !Task.isCancelled else { return }
        let ticket = UUID()
        observation = ticket
        pause = nil
        retrying = false
        var failures = 0
        var finalReads = 0
        let limit = max(1, maximumReads)
        defer { if observation == ticket { loading = false } }
        for index in 0..<limit {
            guard observation == ticket, !Task.isCancelled else { return }
            loading = true
            do {
                let result = try await read()
                guard observation == ticket, !Task.isCancelled else { return }
                if let status = result.generationStatus, status.isTerminal { terminal = status }
                entries = result.items
                loaded = true
                failures = 0
            } catch {
                guard observation == ticket, !Task.isCancelled else { return }
                failures += 1
            }
            loading = false
            retrying = false
            let final = !active || terminal != nil
            if failures >= 3 || (failures > 0 && (final || index + 1 == limit)) {
                pause = .unavailable
                return
            }
            if final {
                // A terminal SSE event may race the last tool write on an older server.
                guard entries.contains(where: \.isRunning) else { return }
                finalReads += 1
                if finalReads >= 3 || index + 1 == limit { pause = .incomplete; return }
            } else if index + 1 == limit {
                pause = .limit
                return
            }
            retrying = failures > 0
            do { try await Task.sleep(for: final ? finalInterval : interval) } catch { return }
        }
    }
}

struct AssistantTraceIdentity: Hashable {
    let api: UUID
    let conversation: String
    let generation: String
}

private struct TraceWatch: Equatable {
    let active: Bool
    let background: Bool
    let retry: Int
}

@MainActor struct AssistantTraceView: View {
    @StateObject private var store: AssistantTraceStore
    @State private var disclosure: AssistantTraceDisclosureState
    @State private var retry = 0
    private let active: Bool
    private let progressChanged: (() -> Void)?
    @Environment(\.scenePhase) private var phase
    @Environment(\.jizhangThemePreset) private var preset
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(api: APIClient, conversationID: String, generationID: String, autoExpand: Bool,
         active: Bool = false, progressChanged: (() -> Void)? = nil) {
        _store = StateObject(wrappedValue: AssistantTraceStore(
            api: api, conversationID: conversationID, generationID: generationID))
        _disclosure = State(initialValue: AssistantTraceDisclosureState(autoExpand: autoExpand))
        self.active = active
        self.progressChanged = progressChanged
    }

    private var updating: Bool { active && store.terminal == nil && store.pause == nil }
    private var expanded: Bool { disclosure.isExpanded && !store.entries.isEmpty }

    private var summary: String {
        if store.retrying { return "执行步骤读取失败，正在重试…" }
        if store.entries.isEmpty {
            if updating { return "正在等待 AI 回复…" }
            if store.pause != nil { return "执行步骤" }
            return store.loaded ? "无执行步骤记录" : "正在读取执行步骤…"
        }
        let count = "执行步骤 · \(store.entries.count) 步"
        if let running = store.entries.last(where: \.isRunning) {
            return count + (updating ? " · " + running.displayTitle + "进行中" : " · 状态待核对")
        }
        switch store.terminal {
        case .cancelled: return count + " · 已停止"
        case .interrupted: return count + " · 已中断"
        case .failed: return count + " · 生成失败"
        default: break
        }
        let failed = store.entries.filter(\.isFailed).count
        if failed > 0 { return count + " · \(failed) 步失败" }
        if store.pause != nil || store.entries.contains(where: { $0.status != "ok" }) { return count }
        return count + (updating ? " · 等待后续回复" : " · 步骤已完成")
    }

    var body: some View {
        let palette = preset.palette(for: colorScheme)
        let watch = TraceWatch(active: active, background: phase == .background, retry: retry)
        VStack(alignment: .leading, spacing: 6) {
            if store.entries.isEmpty {
                HStack(spacing: 8) {
                    if updating || store.loading { ProgressView().controlSize(.small) }
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Button {
                    withAnimation(AppMotion.resolve(AppMotion.snappy, reduceMotion: reduceMotion)) {
                        disclosure.toggle(hasEntries: true)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
                        Text(summary).font(.caption.weight(.medium)).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "收起执行步骤" : "展开执行步骤")
                .accessibilityValue(summary)
            }
            if expanded {
                ForEach(store.entries) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: entry.systemImage).frame(width: 18)
                        Text(entry.displayTitle).fontWeight(.medium)
                        Spacer(minLength: 0)
                        Text(entry.statusLabel(updating: updating)).monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(entry.isFailed ? palette.warningTint : Color.secondary)
                    .accessibilityElement(children: .combine)
                }
            }
            if let pause = store.pause {
                Text(pause.label).font(.caption).foregroundStyle(palette.warningTint)
                Button { retry &+= 1 } label: {
                    Label(active && store.terminal == nil ? "恢复步骤更新" : "重新读取步骤",
                          systemImage: "arrow.clockwise").font(.caption).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: watch) {
            guard !watch.background else { return }
            await store.observe(active: watch.active)
        }
        .onChange(of: store.entries, initial: true) { old, entries in
            disclosure.receive(hasEntries: !entries.isEmpty, hasFailure: entries.contains(where: \.isFailed))
            if old != entries && active { progressChanged?() }
        }
    }
}
