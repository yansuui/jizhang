import SwiftUI
import UIKit
import XCTest
@testable import Jizhang

final class AssistantDailyReviewNavigationTests: XCTestCase {
    private func conversation(_ id: String) -> AssistantConversation {
        AssistantConversation(id: id, title: id, archived: false, createdAt: 1, updatedAt: 1)
    }

    private func intent(_ owner: UUID, day: String = "2026-12-09", conversationID: String? = nil,
                        mayStart: Bool = true) -> AssistantLaunchIntent {
        AssistantLaunchIntent(id: "owner." + day, apiIdentity: owner, date: day, timeZone: "Asia/Shanghai",
            clientRequestID: "request-" + day, conversationID: conversationID, mayStart: mayStart)
    }

    func testReviewReplacesAnAlreadyOpenChatWithOneDestination() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        navigation.open(conversation("ordinary-chat"))
        let review = intent(owner)
        XCTAssertTrue(navigation.beginReview(review))
        XCTAssertEqual(navigation.preparingReviewDate, "2026-12-09")
        XCTAssertTrue(navigation.resolveReview(conversation("daily-chat"), for: review))
        XCTAssertEqual(navigation.path.map(\.id), ["daily-chat"])
        XCTAssertNil(navigation.preparingReviewDate)
    }

    func testNewerReviewRejectsAnOlderCompletion() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        navigation.open(conversation("ordinary-chat"))
        let a = intent(owner), b = intent(owner, day: "2026-12-10")
        navigation.beginReview(a); navigation.beginReview(b)
        XCTAssertFalse(navigation.resolveReview(conversation("day-a"), for: a))
        XCTAssertEqual(navigation.path.map(\.id), ["ordinary-chat"])
        XCTAssertEqual(navigation.preparingReviewDate, b.date)
        XCTAssertTrue(navigation.resolveReview(conversation("day-b"), for: b))
        XCTAssertEqual(navigation.path.map(\.id), ["day-b"])
    }

    func testManualChatChoiceRejectsPendingReviewNavigation() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        let review = intent(owner)
        navigation.beginReview(review)
        navigation.open(conversation("user-choice"))
        XCTAssertFalse(navigation.resolveReview(conversation("daily-chat"), for: review))
        XCTAssertEqual(navigation.path.map(\.id), ["user-choice"])
        XCTAssertNil(navigation.pendingReview)
    }

    func testBackNavigationRejectsPendingReviewButUnchangedBindingDoesNot() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        navigation.open(conversation("ordinary-chat"))
        let review = intent(owner)
        navigation.beginReview(review)
        navigation.updatePath(navigation.path)
        XCTAssertEqual(navigation.pendingReview, review)
        navigation.updatePath([])
        XCTAssertFalse(navigation.resolveReview(conversation("daily-chat"), for: review))
        XCTAssertTrue(navigation.path.isEmpty)
    }

    func testDifferentOwnerAndChangedReceiptCannotPublishAReview() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        let review = intent(owner)
        navigation.beginReview(review)
        XCTAssertFalse(navigation.beginReview(intent(UUID())))
        let changed = AssistantLaunchIntent(id: review.id, apiIdentity: owner, date: "2026-12-10",
            timeZone: review.timeZone, clientRequestID: review.clientRequestID,
            conversationID: nil, mayStart: true, presentationID: review.presentationID)
        XCTAssertFalse(navigation.resolveReview(conversation("wrong-day"), for: changed))
        XCTAssertEqual(navigation.pendingReview, review)
        XCTAssertTrue(navigation.path.isEmpty)
    }

    func testRepeatTapUsesNewPresentationButNeverStacksTheSameChat() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        let first = intent(owner, conversationID: "daily-chat", mayStart: false)
        let repeated = intent(owner, conversationID: "daily-chat", mayStart: false)
        navigation.beginReview(first); navigation.beginReview(repeated)
        XCTAssertFalse(navigation.resolveReview(conversation("daily-chat"), for: first))
        XCTAssertTrue(navigation.resolveReview(conversation("daily-chat"), for: repeated))
        navigation.beginReview(intent(owner, conversationID: "daily-chat", mayStart: false))
        let pending = navigation.pendingReview!
        XCTAssertTrue(navigation.resolveReview(conversation("daily-chat"), for: pending))
        XCTAssertEqual(navigation.path.map(\.id), ["daily-chat"])
    }

    func testFailureAndDepartureClearPreparationWithoutStealingTheCurrentChat() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        navigation.open(conversation("ordinary-chat"))
        let review = intent(owner)
        navigation.beginReview(review)
        XCTAssertTrue(navigation.resolveReview(nil, for: review))
        XCTAssertNil(navigation.preparingReviewDate)
        XCTAssertEqual(navigation.path.map(\.id), ["ordinary-chat"])
        navigation.beginReview(review); navigation.invalidateReview()
        XCTAssertFalse(navigation.resolveReview(conversation("daily-chat"), for: review))
        XCTAssertEqual(navigation.path.map(\.id), ["ordinary-chat"])
    }

    func testEarlierManualCreationCannotReplaceANewerReview() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        let manual = navigation.beginManualNavigation()
        let review = intent(owner)
        navigation.beginReview(review)
        XCTAssertFalse(navigation.resolveManualNavigation(conversation("late-manual"), revision: manual))
        XCTAssertEqual(navigation.pendingReview, review)
        XCTAssertTrue(navigation.resolveReview(conversation("daily-chat"), for: review))
        XCTAssertEqual(navigation.path.map(\.id), ["daily-chat"])
    }

    func testNewManualCreationAndDepartureRejectOlderNavigationTickets() {
        let owner = UUID()
        var navigation = AssistantReviewNavigation(apiIdentity: owner)
        let a = navigation.beginManualNavigation(), b = navigation.beginManualNavigation()
        XCTAssertFalse(navigation.resolveManualNavigation(conversation("old-manual"), revision: a))
        XCTAssertTrue(navigation.resolveManualNavigation(conversation("new-manual"), revision: b))
        let departed = navigation.beginManualNavigation()
        navigation.invalidateReview()
        XCTAssertFalse(navigation.resolveManualNavigation(conversation("late-manual"), revision: departed))
        XCTAssertEqual(navigation.path.map(\.id), ["new-manual"])
    }

    /// Real SwiftUI navigation, synthetic API and notification center. A workspace GET is
    /// reached by the visible chat's open() task, not by daily launch reconciliation.
    /// This verifies the container lifecycle; it is not a real OS notification or Provider test.
    @MainActor func testReminderOpensItsResultFromAPushedChatAndRepeatTapDoesNotInferAgain() async throws {
        let capabilities = expectation(description: "Assistant capabilities loaded")
        let network = DailyReviewNavigationNetwork(onCapabilities: { capabilities.fulfill() })
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoreMockURLProtocol.self]
        let api = try APIClient(baseURL: ServerAddress.parse("https://example.com"),
            credentialStore: CoreMemoryCredentialStore(), restoreSession: false, configuration: configuration)
        CoreMockURLProtocol.setHandler { try network.reply($0) }
        defer { api.invalidate(); CoreMockURLProtocol.setHandler(nil) }
        let user = try JSONDecoder().decode(AuthenticatedUser.self,
            from: Data(#"{"id":"daily-navigation-owner","username":"测试用户","expiresAt":4102444800000}"#.utf8))
        let suite = "daily-navigation-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let reminders = DailyReminderStore(center: ReminderCenterFixture(), preferences: preferences,
            outbox: ReminderOutboxFixture(preferences: preferences))
        reminders.updateSession(api: api, user: user)
        let owner = try XCTUnwrap(reminders.owner)
        let selection = DailyReviewTabSelection()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let controller = UIHostingController(rootView:
            DailyReviewReminderHost(api: api, user: user, selection: selection).environmentObject(reminders))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            reminders.deactivate()
            window.isHidden = true; window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        await fulfillment(of: [capabilities], timeout: 10)
        await reminders.waitForScheduling()
        let deliveredA = DailyReminderDelivery(ownerKey: owner.key, kind: .review,
            deliveredAt: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-09T13:00:00Z")))
        let deliveredB = DailyReminderDelivery(ownerKey: owner.key, kind: .review,
            deliveredAt: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-10T13:00:00Z")))
        // Only a new GET after this tap can satisfy it. A duplicate read of the first
        // chat before the last tap must never count as reopening that chat.
        @MainActor func waitForChat(_ id: String, after previousCount: Int) async throws -> Bool {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(10))
            var wasIdle = false
            while clock.now < deadline {
                let reads = network.openedChats
                if reads.count > previousCount, reads.last == id {
                    // The destination's .task can start before the push finishes.
                    controller.view.layoutIfNeeded()
                    let idle = window.isKeyWindow && UIKitPresentationStatus.controllerTreeIsFree(controller)
                    if idle && wasIdle { return true }
                    wasIdle = idle
                } else {
                    wasIdle = false
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        for (delivery, id) in [(deliveredA, "day-a"), (deliveredB, "day-b"), (deliveredA, "day-a")] {
            let previousCount = network.openedChats.count
            reminders.receive(delivery)
            guard try await waitForChat(id, after: previousCount) else {
                let reads = network.openedChats.dropFirst(previousCount)
                XCTFail("Expected \(id) within 10s. Workspace reads after tap: \(Array(reads)), " +
                        "reviews: \(network.reviewDates), key window: \(window.isKeyWindow), " +
                        "idle: \(UIKitPresentationStatus.controllerTreeIsFree(controller))")
                return
            }
        }
        XCTAssertEqual(selection.tab, .assistant)
        XCTAssertEqual(network.conversationCreates, 2)
        XCTAssertEqual(network.reviewDates, ["2026-12-09", "2026-12-10"])
        XCTAssertEqual(network.reviewRequestIDs.count, 2)
        XCTAssertEqual(Set(network.reviewRequestIDs).count, 2)
        XCTAssertEqual(api.ledgerRevision, 0)
        controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "daily-review-reminder-reopened-original-result"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor private final class DailyReviewTabSelection: ObservableObject {
    @Published var tab = JizhangTab.assistant
}

@MainActor private struct DailyReviewReminderHost: View {
    let api: APIClient
    let user: AuthenticatedUser
    @ObservedObject var selection: DailyReviewTabSelection
    var body: some View {
        MainTabView(api: api, user: user, selectedTab: $selection.tab, onLogout: {})
    }
}

private final class DailyReviewNavigationNetwork: @unchecked Sendable {
    private let lock = NSLock()
    private var creates = 0
    private var submitted = Set<String>()
    private var dates: [String] = []
    private var requestIDs: [String] = []
    private var workspaceReads: [String] = []
    private var capabilityReads = 0
    private let onCapabilities: () -> Void
    private let days = ["day-a": "2026-12-09", "day-b": "2026-12-10"]

    init(onCapabilities: @escaping () -> Void) { self.onCapabilities = onCapabilities }
    var openedChats: [String] { lock.withLock { workspaceReads } }
    var conversationCreates: Int { lock.withLock { creates } }
    var reviewDates: [String] { lock.withLock { dates } }
    var reviewRequestIDs: [String] { lock.withLock { requestIDs } }

    func reply(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let path = try XCTUnwrap(request.url?.path)
        let value: [String: Any]
        if path == "/api/v1/assistant/conversations", request.httpMethod == "POST" {
            let count = lock.withLock { creates += 1; return creates }
            XCTAssertLessThanOrEqual(count, 2)
            let id = count == 1 ? "day-a" : "day-b"
            value = ["id": id, "title": "每日复盘 · " + days[id]!, "archived": false, "createdAt": 1, "updatedAt": 1]
        } else if path.hasSuffix("/daily-review"), request.httpMethod == "POST" {
            let id = try conversationID(path)
            let body = try requestBody(request)
            XCTAssertEqual(body["date"] as? String, days[id])
            XCTAssertEqual(body["timeZone"] as? String, "Asia/Shanghai")
            let date = try XCTUnwrap(body["date"] as? String)
            let requestID = try XCTUnwrap(body["clientRequestId"] as? String)
            lock.withLock { submitted.insert(id); dates.append(date); requestIDs.append(requestID) }
            value = ["generation": try generation(id)]
        } else if request.httpMethod != "GET" {
            XCTFail("Unexpected write in a read-only daily review: \(path)")
            throw URLError(.unsupportedURL)
        } else if path == "/api/v1/assistant/workspace/capabilities" {
            value = ["version": 1, "items": [], "nativeActions": []]
            if lock.withLock({ capabilityReads += 1; return capabilityReads }) == 1 { onCapabilities() }
        } else if path == "/api/v1/ai/config" {
            value = ["configured": true, "enabled": true, "encryptionKeyConfigured": true,
                "hasSecret": true, "mode": "chat-completions", "name": "", "url": "https://example.com/model",
                "method": "POST", "model": "fixture", "timeoutMs": 20000, "headers": [String: String](),
                "auth": ["kind": "bearer"], "bodyTemplate": NSNull(), "responsePath": "choices[0].message.content", "updatedAt": 1]
        } else if path.hasPrefix("/api/v1/assistant/conversations/"), path.hasSuffix("/messages") {
            let id = try conversationID(path)
            if lock.withLock({ submitted.contains(id) }) { value = ["items": try messages(id)] }
            else { value = ["items": []] }
        } else if path.hasPrefix("/api/v1/assistant/conversations/"), path.hasSuffix("/generations") {
            let id = try conversationID(path)
            if lock.withLock({ submitted.contains(id) }) { value = ["items": [try generation(id)]] }
            else { value = ["items": []] }
        } else if path.hasPrefix("/api/v1/assistant/conversations/"), path.hasSuffix("/workspace") {
            let id = try conversationID(path)
            value = ["workflow": NSNull()]
            lock.withLock { workspaceReads.append(id) }
        } else { value = ["items": []] }
        return (try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(request.url), statusCode: 200,
            httpVersion: nil, headerFields: ["Content-Type": "application/json"])),
            try JSONSerialization.data(withJSONObject: value))
    }

    private func conversationID(_ path: String) throws -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 4, parts[3] == "conversations", days[String(parts[4])] != nil else {
            throw URLError(.unsupportedURL)
        }
        return String(parts[4])
    }

    private func generation(_ id: String) throws -> [String: Any] {
        let messages = try messages(id)
        return ["version": 1, "id": "generation-" + id, "conversationId": id, "userMessageId": "user-" + id,
            "status": "completed", "delivery": "buffered", "lastSeq": 0, "createdAt": 1, "updatedAt": 1,
            "partialMessages": [], "messageIds": messages.map { $0["id"]! }, "messages": messages, "outcome": "answer"]
    }

    private func messages(_ id: String) throws -> [[String: Any]] {
        let day = try XCTUnwrap(days[id])
        let from = Int64(try XCTUnwrap(ISO8601DateFormatter().date(from: day + "T00:00:00+08:00")).timeIntervalSince1970 * 1000)
        let data: [String: Any] = ["from": from, "to": from + 86400000, "date": day,
            "totals": ["incomeCents": 5000, "expenseCents": 3600, "netCents": 1400, "salaryCents": 0,
                "refundIncomeCents": 0, "transactionCount": 3],
            "categories": ["items": [["categoryName": "餐饮", "amountCents": 3600]], "total": 1],
            "accounts": ["items": [["name": "测试账户", "count": 3, "expenseCents": 3600, "incomeCents": 5000]], "total": 1],
            "potentialIssues": ["items": [], "total": 0]]
        return [
            ["id": "result-" + id, "conversationId": id, "role": "assistant", "kind": "result", "createdAt": from,
                "content": ["version": 1, "generationId": "generation-" + id,
                    "result": ["version": 1, "toolName": "daily.review", "summary": day + " 每日复盘事实（只读）", "data": data]]],
            ["id": "answer-" + id, "conversationId": id, "role": "assistant", "kind": "text", "createdAt": from + 1,
                "content": ["version": 1, "generationId": "generation-" + id, "text": "测试数据：\(day) 支出 36 元，主要是餐饮。"]]
        ]
    }

    private func requestBody(_ request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody { data = body }
        else if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var body = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
                if count == 0 { break }
                body.append(buffer, count: count)
            }
            data = body
        } else { throw URLError(.cannotDecodeContentData) }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
