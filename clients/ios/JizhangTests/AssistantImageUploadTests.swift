import XCTest
@testable import Jizhang

final class AssistantImageUploadTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        ImageUploadURLProtocol.configure(nil)
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories.removeAll()
        super.tearDown()
    }

    @MainActor
    func testProtectedBodyRoundTripAndManifestDoesNotContainPrivatePayload() throws {
        let storage = makeStorage()
        let submission = image(text: "private merchant note")
        let record = try makeRecord(submission)
        try storage.stage(submission, record: record)
        let restored = try XCTUnwrap(storage.load().first)
        XCTAssertEqual(restored, record)
        XCTAssertEqual(try storage.submission(restored).body, submission.body)
        let manifest = try JSONEncoder().encode(restored)
        let text = String(decoding: manifest, as: UTF8.self)
        for forbidden in ["private merchant note", "receipt.jpg", "fileBase64", "jizhang_session", "fixture-token"] {
            XCTAssertFalse(text.contains(forbidden))
        }
        try assertFileProtection(storage.bodyURL(record.id), suffix: "body")
        XCTAssertEqual(try storage.bodyURL(record.id).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        try storage.remove(record.id)
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.bodyURL(record.id).path))
    }

    @MainActor
    func testAllStoredFilesRetainProtectionAndBackupExclusionAfterAtomicRewrite() throws {
        let storage = makeStorage()
        let submission = image()
        let record = try makeRecord(submission)
        for pass in 1...2 {
            let response = Data(repeating: UInt8(pass), count: pass)
            try storage.stage(submission, record: record)
            try storage.saveResponse(response, id: record.id)
            XCTAssertEqual(try storage.load().first, record)
            XCTAssertEqual(try storage.submission(record).body, submission.body)
            XCTAssertEqual(try storage.response(record.id), response)
            for suffix in ["body", "json", "response"] {
                let file = storage.directory.appendingPathComponent(record.id.uuidString + "." + suffix)
                try assertFileProtection(file, suffix: suffix)
                XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, suffix)
            }
        }
    }

    @MainActor
    func testOrphanCleanupKeepsOnlyManifestOwnedImage() throws {
        let storage = makeStorage()
        let submission = image()
        let kept = try makeRecord(submission)
        let removed = try makeRecord(image())
        try storage.stage(submission, record: kept)
        try storage.stage(image(requestID: removed.requestID), record: removed)
        try storage.removeOrphans(keeping: [kept.id])
        XCTAssertEqual(try storage.load().map(\.id), [kept.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.bodyURL(removed.id).path))
    }

    @MainActor
    func testStagingRejectsOversizedAndUnsupportedImagesBeforeSending() throws {
        let storage = makeStorage()
        for file in [AssistantImageFile(name: "bad.webp", data: Data([1]), contentType: "image/webp"),
                     AssistantImageFile(name: "big.jpg", data: Data(repeating: 1, count: 2 * 1_024 * 1_024 + 1), contentType: "image/jpeg")] {
            let submission = AssistantImageSubmission(file: file, text: "test")
            XCTAssertThrowsError(try storage.stage(submission, record: makeRecord(submission)))
        }
        XCTAssertTrue(try storage.load().isEmpty)
    }

    @MainActor
    func testBackgroundRequestHasSameAuthCSRFAndNoInMemoryBody() throws {
        let api = try makeAPI(); defer { api.invalidate() }
        let request = try api.imageUploadRequest(conversationID: "a/b")
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/assistant/conversations/a%2Fb/messages")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "jizhang_session=fixture-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Requested-With"), "fetch")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json; charset=utf-8")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.httpBodyStream)
        XCTAssertEqual(request.timeoutInterval, 240)
        api.invalidate()
        XCTAssertThrowsError(try api.imageUploadRequest(conversationID: "a"))
    }

    @MainActor
    func testResponseRejectsForeignOriginRouteMIMEAndSize() throws {
        let url = URL(string: "https://example.com/api/v1/assistant/conversations/a/messages")!
        for (target, type, length) in [
            ("https://foreign.example/api/v1/assistant/conversations/a/messages", "application/json", "2"),
            ("https://example.com/api/v1/assistant/conversations/b/messages", "application/json", "2"),
            (url.absoluteString, "text/html", "2"), (url.absoluteString, "application/json", "1001")
        ] {
            let response = HTTPURLResponse(url: URL(string: target)!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": type, "Content-Length": length])!
            XCTAssertThrowsError(try AssistantImageUploadResponse.validate(response, expectedURL: url, byteLimit: 1000))
        }
        let valid = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json; charset=utf-8"])!
        XCTAssertNoThrow(try AssistantImageUploadResponse.validate(valid, expectedURL: url, byteLimit: 1000))
        XCTAssertThrowsError(try AssistantImageUploadResponse.decode(Data("{\"items\":[]}".utf8), conversationID: "a"))
        XCTAssertThrowsError(try AssistantImageUploadResponse.decode(history("b"), conversationID: "a"))
    }

    @MainActor
    func testFileBackedUploadCompletesAndNeverMutatesLedger() async throws {
        let started = expectation(description: "file-backed POST")
        let storage = makeStorage()
        let activity = ImageActivitySpy()
        let manager = makeManager(storage, activity: activity)
        let api = try makeAPI(); defer { api.invalidate() }
        try manager.activate(api: api, user: user())
        api.assistantImageUploads = manager
        let submission = image()
        ImageUploadURLProtocol.configure { transport in
            XCTAssertEqual(transport.request.httpMethod, "POST")
            XCTAssertEqual(transport.request.value(forHTTPHeaderField: "Cookie"), "jizhang_session=fixture-token")
            transport.respond(self.history("a"))
            started.fulfill()
        }
        let response = try await manager.upload(submission, conversationID: "a", api: api)
        await fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(response.items.first?.conversationId, "a")
        let record = try XCTUnwrap(manager.visibleRecords(for: api).first)
        XCTAssertEqual(record.state, .completed)
        XCTAssertEqual(try storage.submission(record).body, submission.body)
        XCTAssertEqual(try manager.completedResponse(record, api: api).items, response.items)
        XCTAssertTrue(activity.began.contains(record.id))
        XCTAssertTrue(activity.ended.contains { $0.0 == record.id && $0.1 == .readyForReview })
        XCTAssertEqual(api.ledgerRevision, 0)
        manager.acknowledge(record.id, api: api)
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.bodyURL(record.id).path))
    }

    @MainActor
    func testUncertainResultKeepsFrozenBytesAndIdentityForExplicitRetry() async throws {
        let storage = makeStorage(); let manager = makeManager(storage)
        let api = try makeAPI(); defer { api.invalidate() }
        try manager.activate(api: api, user: user()); api.assistantImageUploads = manager
        let calls = ImageUploadCounter()
        ImageUploadURLProtocol.configure { transport in
            if calls.increment() == 1 { transport.fail(URLError(.networkConnectionLost)) }
            else { transport.respond(self.history("a")) }
        }
        let submission = image()
        do { _ = try await manager.upload(submission, conversationID: "a", api: api); XCTFail("Expected uncertain outcome") }
        catch {}
        let retained = try XCTUnwrap(manager.visibleRecords(for: api).first)
        XCTAssertEqual(retained.state, .uncertain)
        XCTAssertEqual(try storage.submission(retained).body, submission.body)
        _ = try await manager.upload(submission, conversationID: "a", api: api)
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(manager.visibleRecords(for: api).first?.id, retained.id)
        XCTAssertEqual(manager.visibleRecords(for: api).first?.requestID, submission.requestID)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testColdReopenRestoresOrphanWithoutNewPOSTAndExplicitRetryReusesID() async throws {
        let storage = makeStorage(); let api = try makeAPI(); defer { api.invalidate() }
        let submission = image()
        var record = try makeRecord(submission, api: api)
        record.state = .uploading; record.taskID = 999
        try storage.stage(submission, record: record)
        let manager = makeManager(storage)
        try manager.activate(api: api, user: user()); api.assistantImageUploads = manager
        let calls = ImageUploadCounter()
        ImageUploadURLProtocol.configure { transport in calls.increment(); transport.respond(self.history("a")) }
        await manager.reconcileTasks()
        let store = AssistantStore(api: api)
        XCTAssertEqual(calls.value, 0, "Restoration must not start another model request")
        XCTAssertEqual(store.thread("a").pendingImageSubmission?.requestID, submission.requestID)
        XCTAssertFalse(store.thread("a").sending)
        XCTAssertTrue(store.thread("a").composerLocked)
        await store.retryImage(in: "a")
        XCTAssertEqual(calls.value, 1)
        XCTAssertNil(store.thread("a").pendingImageSubmission)
        XCTAssertNil(store.thread("a").backgroundImageID)
        XCTAssertFalse(store.thread("a").composerLocked)
        XCTAssertEqual(store.thread("a").messages.first?.content.card?["status"].stringValue, "pending")
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testCompletedColdStartAdoptsOriginalConversationWithoutPOST() throws {
        let storage = makeStorage(); let api = try makeAPI(); defer { api.invalidate() }
        let submission = image()
        var record = try makeRecord(submission, api: api)
        try storage.stage(submission, record: record)
        try storage.saveResponse(history("a"), id: record.id)
        record.state = .completed; try storage.save(record)
        let activity = ImageActivitySpy()
        let manager = makeManager(storage, activity: activity)
        try manager.activate(api: api, user: user()); api.assistantImageUploads = manager
        let calls = ImageUploadCounter()
        ImageUploadURLProtocol.configure { transport in calls.increment(); transport.fail(URLError(.badServerResponse)) }
        let store = AssistantStore(api: api)
        XCTAssertEqual(store.thread("a").messages.first?.conversationId, "a")
        XCTAssertNil(store.thread("a").backgroundImageID)
        XCTAssertFalse(store.thread("a").composerLocked)
        XCTAssertTrue(activity.ended.contains { $0.0 == record.id && $0.1 == .readyForReview },
                      "Crash before Activity.end must be repaired on restoration")
        XCTAssertTrue(store.thread("b").messages.isEmpty)
        XCTAssertEqual(calls.value, 0)
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertEqual(api.ledgerRevision, 0)
    }

    @MainActor
    func testDifferentCredentialCannotAdoptPriorAccountEvenWithSameUsername() throws {
        let storage = makeStorage(); let old = try makeAPI()
        let submission = image()
        let record = try makeRecord(submission, api: old)
        try storage.stage(submission, record: record)
        let manager = makeManager(storage)
        let newer = try makeAPI(token: "different-token"); defer { old.invalidate(); newer.invalidate() }
        try manager.activate(api: newer, user: user(id: "other-account"))
        XCTAssertTrue(manager.visibleRecords(for: newer).isEmpty)
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.bodyURL(record.id).path))
    }

    @MainActor
    func testCancelRemovesBodyAndLateCompletionCannotPublishIntoNewOwner() async throws {
        let started = expectation(description: "waiting upload")
        let held = ImageUploadHeldTransport()
        ImageUploadURLProtocol.configure { transport in held.set(transport); started.fulfill() }
        let storage = makeStorage(); let manager = makeManager(storage)
        let old = try makeAPI(); defer { old.invalidate() }
        try manager.activate(api: old, user: user()); old.assistantImageUploads = manager
        let work = Task { try await manager.upload(image(), conversationID: "a", api: old) }
        await fulfillment(of: [started], timeout: 3)
        let record = try XCTUnwrap(manager.visibleRecords(for: old).first)
        manager.cancel(conversationID: "a", api: old)
        do { _ = try await work.value; XCTFail("Cancelled upload must not succeed") }
        catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.bodyURL(record.id).path))
        let newer = try makeAPI(token: "new-token"); defer { newer.invalidate() }
        try manager.activate(api: newer, user: user(id: "new-user")); newer.assistantImageUploads = manager
        held.respond(history("a"))
        await Task.yield()
        old.invalidate()
        XCTAssertTrue(manager.isActive(for: newer), "Late old invalidation cannot end the new account")
        XCTAssertTrue(manager.visibleRecords(for: newer).isEmpty)
        XCTAssertEqual(newer.ledgerRevision, 0)
    }

    @MainActor
    func testUnauthorizedBackgroundReplyClearsOnlyMatchingAPI() async throws {
        let storage = makeStorage(); let manager = makeManager(storage)
        let api = try makeAPI(); defer { api.invalidate() }
        try manager.activate(api: api, user: user()); api.assistantImageUploads = manager
        var expired = 0; api.onUnauthorized = { expired += 1 }
        ImageUploadURLProtocol.configure { transport in
            transport.respond(Data("{\"error\":{\"code\":\"UNAUTHORIZED\"}}".utf8), status: 401)
        }
        do { _ = try await manager.upload(image(), conversationID: "a", api: api); XCTFail("401 must fail") } catch {}
        XCTAssertEqual(expired, 1)
        XCTAssertFalse(api.hasSession)
        XCTAssertTrue(try storage.load().isEmpty)
        XCTAssertNil(manager.owner)
    }

    @MainActor
    func testBackgroundCompletionHandlerIsInvokedOnceInEitherOrdering() {
        let first = AssistantImageBackgroundCompletion(); var calls = 0
        first.receive { calls += 1 }; first.finish(); first.finish()
        XCTAssertEqual(calls, 1)
        first.receive { calls += 1 }
        XCTAssertEqual(calls, 2)
        let second = AssistantImageBackgroundCompletion()
        second.finish(); second.receive { calls += 1 }; second.finish()
        XCTAssertEqual(calls, 3)
    }

    @MainActor
    private func assertFileProtection(
        _ file: URL,
        suffix: String,
        filePath: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(AssistantImageUploadStore.fileProtectionType,
                       .completeUntilFirstUserAuthentication, suffix, file: filePath, line: line)
        XCTAssertEqual(AssistantImageUploadStore.protectedWritingOptions,
                       [.atomic, .completeFileProtectionUntilFirstUserAuthentication], suffix, file: filePath, line: line)
#if targetEnvironment(simulator)
        // Simulator filesystems don't expose persisted iOS protection-key evidence.
#else
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType,
                       .completeUntilFirstUserAuthentication, suffix, file: filePath, line: line)
#endif
    }

    @MainActor
    private func makeStorage() -> AssistantImageUploadStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        directories.append(url)
        return AssistantImageUploadStore(directory: url)
    }

    @MainActor
    private func makeManager(_ storage: AssistantImageUploadStore, activity: ImageActivitySpy? = nil) -> AssistantImageUploadCoordinator {
        AssistantImageUploadCoordinator(storage: storage, activity: activity ?? ImageActivitySpy(), configuration: {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ImageUploadURLProtocol.self]
            return config
        })
    }

    @MainActor
    private func makeAPI(token: String = "fixture-token") throws -> APIClient {
        let credentials = CoreMemoryCredentialStore()
        try credentials.save(SessionCookie(value: token, domain: "example.com", path: "/", secure: true,
            hostOnly: true, expiresAt: Date().addingTimeInterval(3_600)), server: "https://example.com")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageUploadURLProtocol.self]
        return try APIClient(baseURL: URL(string: "https://example.com")!, credentialStore: credentials, configuration: configuration)
    }

    private func user(id: String = "account-a") throws -> AuthenticatedUser {
        try JSONDecoder().decode(AuthenticatedUser.self,
            from: Data("{\"id\":\"\(id)\",\"username\":\"fixture\",\"expiresAt\":4102444800000}".utf8))
    }

    @MainActor
    private func makeRecord(_ submission: AssistantImageSubmission, api: APIClient? = nil) throws -> AssistantImageUploadRecord {
        let client = try api ?? makeAPI()
        defer { if api == nil { client.invalidate() } }
        let owner = try client.imageUploadOwner(user: user())
        return AssistantImageUploadRecord(id: UUID(), ownerKey: owner.key, credentialFingerprint: owner.credentialFingerprint,
            origin: client.baseURL.absoluteString, conversationID: "a", requestID: submission.requestID)
    }

    private func image(requestID: String = UUID().uuidString, text: String = "请核对草案") -> AssistantImageSubmission {
        AssistantImageSubmission(requestID: requestID,
            file: AssistantImageFile(name: "receipt.jpg", data: Data([255, 216, 1, 217]), contentType: "image/jpeg"), text: text)
    }

    private func history(_ id: String) -> Data {
        Data("{\"items\":[{\"id\":\"draft-1\",\"conversationId\":\"\(id)\",\"role\":\"assistant\",\"kind\":\"tool-card\",\"content\":{\"version\":1,\"card\":{\"status\":\"pending\",\"toolName\":\"transaction.create\"}},\"createdAt\":1000}]}".utf8)
    }
}

@MainActor private final class ImageActivitySpy: AssistantImageActivityManaging {
    var began: [UUID] = []
    var ended: [(UUID, AssistantImagePhase)] = []
    func begin(_ id: UUID) { began.append(id) }
    func update(_ id: UUID, phase: AssistantImagePhase, percent: Int?) {}
    func end(_ id: UUID, phase: AssistantImagePhase, immediately: Bool) { ended.append((id, phase)) }
    func retainOnly(_ ids: Set<UUID>) {}
}

private final class ImageUploadCounter: @unchecked Sendable {
    private let lock = NSLock(); private var count = 0
    @discardableResult func increment() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}

private final class ImageUploadHeldTransport: @unchecked Sendable {
    private let lock = NSLock(); private var held: ImageUploadURLProtocol?
    func set(_ value: ImageUploadURLProtocol) { lock.withLock { held = value } }
    func respond(_ data: Data) { lock.withLock { held }?.respond(data) }
}

private final class ImageUploadURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((ImageUploadURLProtocol) -> Void)?
    static func configure(_ value: ((ImageUploadURLProtocol) -> Void)?) { lock.withLock { handler = value } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let callback = Self.lock.withLock({ Self.handler }) { callback(self) }
        else { fail(URLError(.badServerResponse)) }
    }
    override func stopLoading() {}
    func respond(_ data: Data, status: Int = 200) {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]) else { fail(URLError(.badServerResponse)); return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    func fail(_ error: Error) { client?.urlProtocol(self, didFailWithError: error) }
}
