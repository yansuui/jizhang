import ActivityKit
import Foundation

/// Generic, privacy-safe state shared by the app and the widget extension.
enum AssistantImagePhase: String, Codable, Hashable, CaseIterable {
    case preparing
    case uploading
    case recognizing
    case readyForReview
    case failed
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .readyForReview, .failed, .cancelled:
            return true
        case .preparing, .uploading, .recognizing:
            return false
        }
    }

    var title: String {
        switch self {
        case .preparing: return "准备中"
        case .uploading: return "正在上传"
        case .recognizing: return "正在识别"
        case .readyForReview: return "待核对"
        case .failed: return "处理失败"
        case .cancelled: return "已取消"
        }
    }

    var symbol: String {
        switch self {
        case .preparing: return "hourglass"
        case .uploading: return "arrow.up.doc"
        case .recognizing: return "sparkles"
        case .readyForReview: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        case .cancelled: return "xmark.circle"
        }
    }
}

struct AssistantImageActivityAttributes: ActivityAttributes {
    let submissionID: UUID

    struct ContentState: Codable, Hashable {
        let phase: AssistantImagePhase
        let percent: Int?

        init(phase: AssistantImagePhase, percent: Int? = nil) {
            self.phase = phase
            if phase == .uploading, let percent {
                self.percent = min(max(percent, 0), 100)
            } else {
                self.percent = nil
            }
        }
    }
}
