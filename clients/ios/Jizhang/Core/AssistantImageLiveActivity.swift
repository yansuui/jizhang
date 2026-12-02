import ActivityKit
import UIKit

@MainActor
protocol AssistantImageActivityManaging: AnyObject {
    func begin(_ id: UUID)
    func update(_ id: UUID, phase: AssistantImagePhase, percent: Int?)
    func end(_ id: UUID, phase: AssistantImagePhase, immediately: Bool)
    func retainOnly(_ ids: Set<UUID>)
}

@MainActor
final class AssistantImageLiveActivity: AssistantImageActivityManaging {
    static let shared = AssistantImageLiveActivity()

    private struct PendingOperation {
        let token: UUID
        let task: Task<Void, Never>
    }

    private var epoch: UInt64 = 0
    private var pending: [UUID: PendingOperation] = [:]
    private var attemptedIDs: Set<UUID> = []

    private init() {}

    func begin(_ id: UUID) {
        enqueue(id) { [weak self] currentEpoch in
            guard let self, self.epoch == currentEpoch else { return }
            if self.activity(for: id) != nil {
                self.attemptedIDs.insert(id)
                return
            }
            guard !self.attemptedIDs.contains(id),
                  UIApplication.shared.applicationState == .active,
                  ActivityAuthorizationInfo().areActivitiesEnabled else {
                return
            }
            self.attemptedIDs.insert(id)

            let attributes = AssistantImageActivityAttributes(submissionID: id)
            let content = ActivityContent(
                state: AssistantImageActivityAttributes.ContentState(phase: .preparing),
                staleDate: nil
            )
            do {
                let activity = try Activity<AssistantImageActivityAttributes>.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                guard self.epoch == currentEpoch else {
                    await activity.end(nil, dismissalPolicy: .immediate)
                    return
                }
            } catch {
                // Live Activities are best-effort and must not block the upload.
            }
        }
    }

    func update(_ id: UUID, phase: AssistantImagePhase, percent: Int? = nil) {
        enqueue(id) { [weak self] currentEpoch in
            guard let self, self.epoch == currentEpoch,
                  let activity = self.activity(for: id) else {
                return
            }
            let content = ActivityContent(
                state: AssistantImageActivityAttributes.ContentState(phase: phase, percent: percent),
                staleDate: nil
            )
            await activity.update(content)
        }
    }

    func end(_ id: UUID, phase: AssistantImagePhase, immediately: Bool = false) {
        enqueue(id) { [weak self] currentEpoch in
            guard let self, self.epoch == currentEpoch,
                  let activity = self.activity(for: id) else {
                return
            }
            let content = ActivityContent(
                state: AssistantImageActivityAttributes.ContentState(phase: phase),
                staleDate: nil
            )
            let policy: ActivityUIDismissalPolicy = immediately || phase == .cancelled
                ? .immediate
                : .after(Date().addingTimeInterval(60))
            await activity.end(content, dismissalPolicy: policy)
        }
    }

    /// Removes activities not owned by the current set. Bumping the epoch invalidates
    /// queued callbacks from a previous account/session before cleanup is serialized.
    func retainOnly(_ ids: Set<UUID>) {
        epoch &+= 1
        let obsoleteIDs = Set(Activity<AssistantImageActivityAttributes>.activities.map {
            $0.attributes.submissionID
        }).subtracting(ids)

        for id in obsoleteIDs {
            enqueue(id) { [weak self] currentEpoch in
                guard let self, self.epoch == currentEpoch,
                      let activity = self.activity(for: id) else {
                    return
                }
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private func activity(for id: UUID) -> Activity<AssistantImageActivityAttributes>? {
        Activity<AssistantImageActivityAttributes>.activities.first {
            $0.attributes.submissionID == id
        }
    }

    private func enqueue(
        _ id: UUID,
        operation: @escaping @MainActor (UInt64) async -> Void
    ) {
        let operationEpoch = epoch
        let token = UUID()
        let previous = pending[id]
        let task = Task { @MainActor [weak self] in
            await previous?.task.value
            guard let self else { return }
            guard self.epoch == operationEpoch, !Task.isCancelled else {
                self.finishPending(id, token: token)
                return
            }
            await operation(operationEpoch)
            self.finishPending(id, token: token)
        }
        pending[id] = PendingOperation(token: token, task: task)
    }

    private func finishPending(_ id: UUID, token: UUID) {
        guard pending[id]?.token == token else { return }
        pending.removeValue(forKey: id)
    }
}
