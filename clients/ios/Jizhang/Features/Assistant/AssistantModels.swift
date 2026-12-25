import Foundation

struct AssistantItems<Item: Decodable>: Decodable {
    let items: [Item]
}

struct AssistantConversation: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let archived: Bool
    let createdAt: Int64
    let updatedAt: Int64

    var displayTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "新对话" : title }
    var updatedDate: Date { Date(timeIntervalSince1970: Double(updatedAt) / 1_000) }
}

struct AssistantFault: Codable, Equatable {
    let code: String
    let message: String

    var displayMessage: String {
        switch code {
        case "AI_NOT_CONFIGURED": return "请先完成 AI 配置并启用。"
        case "AI_ENCRYPTION_KEY_REQUIRED": return "服务器尚未设置 AI 密钥加密，请先完成服务器配置。"
        case "AI_SECRET_UNAVAILABLE": return "保存的 API Key 当前不可用，请检查 AI 配置。"
        case "AI_PROVIDER_TIMEOUT": return "AI 回复超时，请稍后再试。"
        case "AI_PROVIDER_ERROR": return "AI 服务暂时不可用，请检查配置或稍后再试。"
        case "AI_RESPONSE_INVALID": return "AI 返回的内容无法识别，请检查模型和接口协议。"
        case "AI_IMAGE_UNSUPPORTED": return "当前 AI 配置不支持图片识别，请切换支持图片的模型。"
        case "ASSISTANT_CHOICE_STALE": return "这个问题已经更新，请刷新对话后继续。"
        case "ASSISTANT_GENERATION_ACTIVE": return "这段对话仍在生成回复，请等待或先停止。"
        case "ASSISTANT_STREAM_BOUNDS":
            // Only fixed, server-owned sentences may select a specific explanation.
            // Never display arbitrary provider bodies or internal exception messages.
            return Self.safeStreamMessages[message] ?? "本次回复未能完成，可以查看已有内容后重新提问。"
        default: return "本次请求未能完成，请刷新核对后重试。"
        }
    }

    private static let safeStreamMessages: [String: String] = [
        "AI 响应超时，本次生成已中断。": "AI 服务响应超时，请稍后重试。",
        "暂时无法连接 AI 服务，本次生成已中断。": "暂时无法连接 AI 服务，请检查服务连接或稍后重试。",
        "AI 服务当前不可用，本次生成已中断。": "AI 服务当前不可用，请检查 AI 配置。",
        "AI 返回内容无法识别，本次生成未产生结果。": "模型这次没有按约定格式返回，可以重试一次；若连续出现，请检查模型配置。",
        "本次生成步骤过多，已中断。": "这次处理步骤达到上限，可缩小范围或继续提问。",
        "本次生成超出时限，已中断。": "这次处理已超时。后台整理可通过任务卡查看进度。",
        "本次生成已停止或超出时限。": "这次处理已停止或超时，请刷新对话核对状态。",
        "配置已变化，请核对后重新发起生成。": "AI 配置已变化，请刷新对话后重新发送。"
    ]
}

struct AssistantClarification: Codable, Equatable, Identifiable {
    struct Option: Codable, Equatable, Identifiable {
        let id: String
        let label: String
    }
    let id: String
    let selection: String
    let question: String
    let options: [Option]
    let allowFreeText: Bool

    var isValid: Bool {
        selection == "single" && !id.isEmpty && !question.isEmpty && question.utf16.count <= 200 &&
        (2...6).contains(options.count) && Set(options.map(\.id)).count == options.count &&
        options.allSatisfy { !$0.id.isEmpty && !$0.label.isEmpty && $0.label.utf16.count <= 100 }
    }
}

struct AssistantProgress: Codable, Equatable { let state: String; let toolName: String? }

struct AssistantMessageContent: Codable, Equatable {
    var version = 1
    var text: String?
    var generationId: String?
    var clarification: AssistantClarification?
    var progress: AssistantProgress?
    var error: AssistantFault?
    var card: JSONValue?
    var result: JSONValue?
    var attachment: JSONValue?
    var importBatch: JSONValue?
}

/// A display-only projection. Image bytes are never read by the timeline or preview.
struct AssistantImageAttachment: Equatable {
    let fileName: String
    let contentType: String?
    let sizeBytes: Int64?

    static func from(_ value: JSONValue) -> Self? {
        let type = value["contentType"].stringValue
        guard value["kind"].stringValue == "image" || ["image/jpeg", "image/png", "image/heic", "image/heif"].contains(type ?? "") else { return nil }
        return Self(fileName: value["fileName"].stringValue ?? "账单图片", contentType: type, sizeBytes: value["sizeBytes"].intValue)
    }

    var summary: String {
        let type: String
        switch contentType {
        case "image/jpeg": type = "JPEG"
        case "image/png": type = "PNG"
        case "image/heic", "image/heif": type = "HEIC / HEIF"
        default: type = "图片"
        }
        guard let sizeBytes, sizeBytes > 0 else { return type }
        return type + " · " + ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct AssistantMessage: Codable, Identifiable, Equatable {
    let id: String
    let conversationId: String
    let role: String
    let kind: String
    let content: AssistantMessageContent
    let createdAt: Int64

    var imageAttachment: AssistantImageAttachment? {
        content.attachment.flatMap { AssistantImageAttachment.from($0) } ??
            content.card.flatMap { AssistantImageAttachment.from($0["attachment"]) }
    }

    var isVisible: Bool {
        if kind == "progress", content.progress?.state == "complete", (content.text ?? "").isEmpty { return false }
        return !(content.text ?? "").isEmpty || content.error != nil || content.card != nil ||
            content.result != nil || content.clarification != nil || content.attachment != nil ||
            content.importBatch != nil || content.progress?.state == "running" || content.progress?.state == "failed"
    }
}

enum AssistantGenerationStatus: String, Codable {
    case accepted, running, completed, failed, cancelled, interrupted
    var isTerminal: Bool { self != .accepted && self != .running }
}

enum AssistantDelivery: String, Codable { case stream, buffered }
enum AssistantOutcome: String, Codable { case answer; case awaitingChoice = "awaiting-choice"; case pendingConfirmation = "pending-confirmation" }

struct AssistantPartial: Codable, Equatable {
    let messageId: String
    let step: Int
    var text: String
    var validated: Bool
}

struct AssistantGenerationSnapshot: Decodable {
    let version: Int
    let id: String
    let conversationId: String
    let userMessageId: String
    let userMessage: AssistantMessage?
    let status: AssistantGenerationStatus
    let delivery: AssistantDelivery
    let lastSeq: Int64
    let createdAt: Int64
    let updatedAt: Int64
    let partialMessages: [AssistantPartial]
    let messageIds: [String]
    let messages: [AssistantMessage]
    let outcome: AssistantOutcome?
    let error: AssistantFault?

    func validate(conversation: String, generation: String? = nil) throws {
        guard version == 1, !id.isEmpty, conversationId == conversation,
              generation == nil || generation == id, lastSeq >= 0,
              outcome == nil || status == .completed,
              partialMessages.count <= 2_048, messages.count <= 2_048,
              Set(partialMessages.map(\.messageId)).count == partialMessages.count,
              messages.allSatisfy({ !$0.id.isEmpty && $0.conversationId == conversation }),
              userMessage == nil || userMessage?.conversationId == conversation,
              userMessage == nil || userMessage?.id == userMessageId,
              partialMessages.allSatisfy({ !$0.messageId.isEmpty && $0.step >= 0 && $0.text.utf16.count <= 24_000 })
        else { throw AssistantProtocolError.invalidSnapshot }
    }
}

struct AssistantGenerationResponse: Decodable { let generation: AssistantGenerationSnapshot }

enum AssistantProtocolError: LocalizedError, Equatable {
    case invalidSnapshot, invalidEvent, sequenceGap, textOffset, oversizedStream, invalidUTF8, prematureEnd
    var errorDescription: String? { "回复连接需要重新核对，请继续接收或刷新对话。" }
}

struct AssistantStreamEvent: Decodable {
    let version: Int
    let generationId: String
    let seq: Int64
    let type: String
    let status: AssistantGenerationStatus?
    let messageId: String?
    let step: Int?
    let offset: Int?
    let text: String?
    let message: AssistantMessage?
    let outcome: AssistantOutcome?
    let messageIds: [String]?
    let error: AssistantFault?
}

/// One reducer owns the durable cursor, partial text and final-message identity.
struct AssistantGenerationState {
    let id: String
    let conversationId: String
    let createdAt: Int64
    var userMessage: AssistantMessage?
    var status: AssistantGenerationStatus
    var delivery: AssistantDelivery
    var lastSeq: Int64
    var partials: [AssistantPartial]
    var messages: [AssistantMessage]
    var outcome: AssistantOutcome?
    var error: AssistantFault?

    init(_ snapshot: AssistantGenerationSnapshot, conversation: String) throws {
        try snapshot.validate(conversation: conversation)
        id = snapshot.id
        conversationId = snapshot.conversationId
        createdAt = snapshot.createdAt
        userMessage = snapshot.userMessage
        status = snapshot.status
        delivery = snapshot.delivery
        lastSeq = snapshot.lastSeq
        partials = snapshot.partialMessages
        messages = snapshot.messages
        outcome = snapshot.outcome
        error = snapshot.error
    }

    @discardableResult
    mutating func reconcile(_ snapshot: AssistantGenerationSnapshot) throws -> Bool {
        try snapshot.validate(conversation: conversationId, generation: id)
        guard snapshot.lastSeq >= lastSeq else { return false }
        // A cancelled/completed state must not regress to a live snapshot at the same cursor.
        guard !status.isTerminal || snapshot.status.isTerminal else { return false }
        self = try AssistantGenerationState(snapshot, conversation: conversationId)
        return true
    }

    @discardableResult
    mutating func apply(_ event: AssistantStreamEvent) throws -> Bool {
        guard event.version == 1, event.generationId == id, event.seq > 0 else { throw AssistantProtocolError.invalidEvent }
        if event.seq <= lastSeq { return false }
        guard event.seq == lastSeq + 1 else { throw AssistantProtocolError.sequenceGap }
        guard !status.isTerminal else { throw AssistantProtocolError.invalidEvent }
        switch event.type {
        case "state":
            guard let value = event.status, !value.isTerminal else { throw AssistantProtocolError.invalidEvent }
            status = value
        case "text-delta":
            guard let messageID = event.messageId, !messageID.isEmpty,
                  let step = event.step, step >= 0, let offset = event.offset, offset >= 0,
                  let text = event.text, !messages.contains(where: { $0.id == messageID })
            else { throw AssistantProtocolError.invalidEvent }
            let index = partials.firstIndex { $0.messageId == messageID }
            let previous = index.map { partials[$0].text } ?? ""
            guard previous.utf16.count == offset else { throw AssistantProtocolError.textOffset }
            guard previous.utf16.count + text.utf16.count <= 24_000 else { throw AssistantProtocolError.oversizedStream }
            if let index {
                guard partials[index].step == step, !partials[index].validated else { throw AssistantProtocolError.invalidEvent }
                partials[index].text += text
            } else {
                partials.append(AssistantPartial(messageId: messageID, step: step, text: text, validated: false))
            }
        case "message":
            guard let message = event.message, !message.id.isEmpty, message.conversationId == conversationId else { throw AssistantProtocolError.invalidEvent }
            if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index] = message }
            else { messages.append(message) }
            partials.removeAll { $0.messageId == message.id }
        case "terminal":
            guard let value = event.status, value.isTerminal,
                  event.outcome == nil || value == .completed,
                  event.messageIds != nil else { throw AssistantProtocolError.invalidEvent }
            status = value
            outcome = event.outcome
            error = event.error
        default: throw AssistantProtocolError.invalidEvent
        }
        lastSeq = event.seq
        return true
    }

    /// A history reload is authoritative for a card already confirmed on another client.
    func merged(with history: [AssistantMessage]) -> [AssistantMessage] {
        var output = history
        var ids = Set(history.map(\.id))
        let additional = (userMessage.map { [$0] } ?? []) + messages
        for message in additional where !ids.contains(message.id) {
            ids.insert(message.id)
            output.append(message)
        }
        for partial in partials.sorted(by: { $0.step < $1.step }) where !ids.contains(partial.messageId) && !partial.text.isEmpty {
            ids.insert(partial.messageId)
            output.append(AssistantMessage(id: partial.messageId, conversationId: conversationId, role: "assistant", kind: "text",
                content: AssistantMessageContent(text: partial.text, generationId: id), createdAt: createdAt + Int64(partial.step)))
        }
        return output.enumerated().sorted {
            $0.element.createdAt == $1.element.createdAt ? $0.offset < $1.offset : $0.element.createdAt < $1.element.createdAt
        }.map(\.element).filter(\.isVisible)
    }
}

enum AssistantPath {
    static func segment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))) ?? ""
    }
    static func conversation(_ id: String) -> String { "/assistant/conversations/\(segment(id))" }
}


/// The UI and store share the exact UTF-16 limit used by the assistant API.
enum AssistantComposerPolicy {
    static let maximumLength = 2_000
    static func canSend(_ draft: String, locked: Bool) -> Bool {
        !locked && draft.utf16.count <= maximumLength &&
            !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Following is earned by an observed bottom position, never by an absent lazy sentinel.
/// Finger lift is not scroll completion: iOS 17 waits for geometry to settle, and iOS 18
/// also reports the native scroll phase. A queued token scroll rechecks this state.
struct AssistantScrollFollowState {
    private(set) var positionAvailable = false
    private(set) var nearBottom = false
    private(set) var following = false
    private var scrollActive = false
    private(set) var userScrollInProgress = false
    private(set) var hasNewContent = false
    private(set) var motionRevision = 0
    private var lastContentOffset: Double?
    private var explicitBottomRequest = false
    private var initialPositionConsumed = false
    private var userHasNavigated = false

    var canPerformScroll: Bool {
        !userScrollInProgress && (explicitBottomRequest || (following && positionAvailable))
    }

    mutating func observe(bottom: Double?, viewportHeight: Double, contentOffset: Double?) {
        if let offset = contentOffset, offset.isFinite {
            if let previous = lastContentOffset, abs(offset - previous) > 0.1 {
                motionRevision += 1
                // Includes VoiceOver/keyboard scrolling, not only touch dragging. Content
                // growth changes the bottom coordinate, but not this offset.
                if offset < previous - 0.1 {
                    following = false
                    explicitBottomRequest = false
                    userScrollInProgress = true
                    userHasNavigated = true
                }
            }
            lastContentOffset = offset
        } else {
            lastContentOffset = nil
        }
        positionAvailable = bottom.map { $0.isFinite && $0 >= 0 } == true &&
            viewportHeight.isFinite && viewportHeight > 0
        nearBottom = positionAvailable && (bottom ?? .infinity) <= viewportHeight + 44
        guard positionAvailable else { following = false; return }
        if nearBottom && !userScrollInProgress {
            following = true
            explicitBottomRequest = false
            hasNewContent = false
        }
    }

    mutating func setScrollActive(_ active: Bool) {
        guard active != scrollActive else { return }
        scrollActive = active
        guard active else { return }
        userScrollInProgress = true
        userHasNavigated = true
        following = false
        explicitBottomRequest = false
        motionRevision += 1
    }

    var settleRevision: Int? {
        userScrollInProgress && !scrollActive ? motionRevision : nil
    }

    mutating func settleUserScroll(ifUnchangedSince revision: Int) {
        guard revision == settleRevision else { return }
        userScrollInProgress = false
        following = positionAvailable && nearBottom
        if following { hasNewContent = false }
    }

    @discardableResult mutating func contentChanged() -> Bool {
        let shouldFollow = following && positionAvailable && !userScrollInProgress
        if !shouldFollow { hasNewContent = true }
        return shouldFollow
    }

    mutating func returnToBottom() {
        explicitBottomRequest = true
        userScrollInProgress = false
        scrollActive = false
        hasNewContent = false
        initialPositionConsumed = true
    }

    @discardableResult mutating func positionInitialHistory() -> Bool {
        guard !initialPositionConsumed else { return false }
        initialPositionConsumed = true
        guard !userHasNavigated, !userScrollInProgress else { return false }
        explicitBottomRequest = true
        return true
    }
}

struct AssistantMarkdownBlock: Identifiable, Equatable {
    enum Kind: Equatable { case paragraph, heading(Int), listItem(String), code(String) }
    let id: Int
    let kind: Kind
    let text: String
}

/// Native, display-only Markdown: no WebView/HTML or interpretation of tool instructions.
/// Each incomplete streaming block remains visible; unmatched inline delimiters use the
/// native Markdown parser's literal fallback rather than dropping the unfinished suffix.
enum AssistantMarkdown {
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    static func blocks(_ text: String) -> [AssistantMarkdownBlock] {
        var output: [AssistantMarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String] = []
        var fence: String?
        var language = ""
        var openingFence = ""
        func append(_ kind: AssistantMarkdownBlock.Kind, _ value: String) {
            output.append(AssistantMarkdownBlock(id: output.count, kind: kind, text: value))
        }
        func flushParagraph() {
            if !paragraph.isEmpty { append(.paragraph, paragraph.joined(separator: "\n")); paragraph = [] }
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let activeFence = fence {
                if trimmed.hasPrefix(activeFence), trimmed.dropFirst(activeFence.count).allSatisfy({ $0 == activeFence.first || $0.isWhitespace }) {
                    append(.code(language), code.joined(separator: "\n"))
                    code = []; fence = nil
                } else { code.append(line) }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                let marker = String(trimmed.prefix(3))
                fence = marker
                language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                openingFence = line
                continue
            }
            if trimmed.isEmpty { flushParagraph(); continue }
            let heading = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(heading), trimmed.dropFirst(heading).first == " " {
                flushParagraph()
                append(.heading(heading), String(trimmed.dropFirst(heading + 1)))
            } else if let (marker, body) = listItem(trimmed) {
                flushParagraph()
                append(.listItem(marker), body)
            } else { paragraph.append(line) }
        }
        flushParagraph()
        if fence != nil {
            // A just-arrived opening fence stays visible until its body arrives.
            append(.code(language), code.isEmpty || code.allSatisfy(\.isEmpty) ? openingFence : code.joined(separator: "\n"))
        }
        return output
    }

    private static func listItem(_ line: String) -> (String, String)? {
        if ["- ", "* ", "+ "].contains(where: line.hasPrefix) { return ("•", String(line.dropFirst(2))) }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard let punctuation = rest.first, punctuation == "." || punctuation == ")", rest.dropFirst().first == " " else { return nil }
        return (String(digits) + String(punctuation), String(rest.dropFirst(2)))
    }
}
