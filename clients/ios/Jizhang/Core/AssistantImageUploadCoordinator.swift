import Combine
import Foundation

struct AssistantImageUploadOwner: Equatable {
    let key: String
    let credentialFingerprint: String
    let apiIdentity: UUID
}

enum AssistantImageUploadResponse {
    static func validate(_ response: URLResponse?, expectedURL: URL, byteLimit: Int) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse, let url = http.url,
              ServerAddress.sameOrigin(expectedURL, url), url.path == expectedURL.path,
              url.query == expectedURL.query, http.expectedContentLength <= Int64(byteLimit) else {
            throw APIError.invalidResponse
        }
        let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased()
            .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
        if (200..<300).contains(http.statusCode) {
            guard type == "application/json" || (type.hasPrefix("application/") && type.hasSuffix("+json")) else {
                throw APIError.invalidResponse
            }
        }
        return http
    }

    static func decode(_ data: Data, conversationID: String) throws -> AssistantItems<AssistantMessage> {
        guard !data.isEmpty, data.count <= AssistantImageUploadStore.maximumResponseBytes else { throw APIError.invalidResponse }
        let response = try JSONDecoder().decode(AssistantItems<AssistantMessage>.self, from: data)
        guard !response.items.isEmpty,
              response.items.allSatisfy({ !$0.id.isEmpty && $0.conversationId == conversationID }),
              Set(response.items.map(\.id)).count == response.items.count else { throw APIError.invalidResponse }
        return response
    }
}

/// Completion is durable before iOS is told that its background event batch is handled.
@MainActor
final class AssistantImageBackgroundCompletion {
    private var handlers: [() -> Void] = []
    private var finished = false

    func receive(_ completion: @escaping () -> Void) {
        if finished { finished = false; completion() }
        else { handlers.append(completion) }
    }

    func finish() {
        guard !handlers.isEmpty else { finished = true; return }
        let callbacks = handlers; handlers.removeAll(); finished = false
        callbacks.forEach { $0() }
    }
}

/// The transport outlives Assistant views. Reattachment enumerates tasks; it never creates a POST.
@MainActor
final class AssistantImageUploadCoordinator: ObservableObject {
    static let identifier = "com.yansuu1.jizhang.ios.assistant-image-upload.v1"
    static let shared = AssistantImageUploadCoordinator()
    @Published private(set) var revision = 0
    private(set) var records: [UUID: AssistantImageUploadRecord] = [:]
    private(set) var owner: AssistantImageUploadOwner?
    private weak var api: APIClient?
    private let storage: AssistantImageUploadStore
    private let activity: AssistantImageActivityManaging
    private let configuration: () -> URLSessionConfiguration
    private var session: URLSession?
    private var delegate: AssistantImageUploadDelegate?
    private var restoring: Task<Void, Never>?
    private var loaded = false
    private var tasks: [UUID: URLSessionTask] = [:]
    private var buffers: [Int: Data] = [:]
    private var responseErrors: [Int: Error] = [:]
    private var waiters: [UUID: [CheckedContinuation<AssistantItems<AssistantMessage>, Error>]] = [:]
    private let backgroundCompletion = AssistantImageBackgroundCompletion()
    private var epoch = UUID()
    private var cancellationTickets: [String: UUID] = [:]

    init(storage: AssistantImageUploadStore? = nil, activity: AssistantImageActivityManaging? = nil,
         configuration: @escaping () -> URLSessionConfiguration = {
             let config = URLSessionConfiguration.background(withIdentifier: AssistantImageUploadCoordinator.identifier)
             config.sessionSendsLaunchEvents = true
             config.isDiscretionary = false
             config.waitsForConnectivity = true
             return config
         }) {
        self.storage = storage ?? AssistantImageUploadStore()
        self.activity = activity ?? AssistantImageLiveActivity.shared
        self.configuration = configuration
    }

    func start() {
        if !loaded {
            do {
                records = Dictionary(uniqueKeysWithValues: try storage.load().map { ($0.id, $0) })
                loaded = true
                try storage.removeOrphans(keeping: Set(records.keys))
            } catch { return } // Locked/unreadable storage is not proof that old submissions disappeared.
        }
        guard session == nil else { return }
        let bridge = AssistantImageUploadDelegate(); bridge.coordinator = self
        let config = configuration()
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 240; config.timeoutIntervalForResource = 300
        delegate = bridge
        session = URLSession(configuration: config, delegate: bridge, delegateQueue: .main)
        restoring = Task { [weak self] in
            guard let self else { return }
            await self.reconcileTasks()
        }
    }

    func activate(api: APIClient, user: AuthenticatedUser) throws {
        let next = try api.imageUploadOwner(user: user)
        start()
        // Replacement ends the old session even if the account ID happens to be the same.
        if let owner, owner.apiIdentity != next.apiIdentity { deactivate(apiIdentity: owner.apiIdentity) }
        self.owner = next; self.api = api
        for record in Array(records.values) where !belongs(record, to: next) { remove(record.id) }
        activity.retainOnly(Set(records.keys))
        for record in records.values where !record.state.isTransferring {
            if record.state == .completed, let data = try? storage.response(record.id),
               let response = try? AssistantImageUploadResponse.decode(data, conversationID: record.conversationID) {
                finishActivity(record.id, response: response)
            } else { activity.end(record.id, phase: .failed, immediately: false) }
        }
        changed()
    }

    func isActive(for api: APIClient) -> Bool { owner?.apiIdentity == api.identity && self.api === api }

    func visibleRecords(for api: APIClient) -> [AssistantImageUploadRecord] {
        guard isActive(for: api), let owner else { return [] }
        return records.values.filter { belongs($0, to: owner) }
    }

    func submission(_ record: AssistantImageUploadRecord, api: APIClient) throws -> AssistantImageSubmission {
        guard isActive(for: api), let owner, belongs(record, to: owner), records[record.id] == record else { throw CancellationError() }
        return try storage.submission(record)
    }

    func completedResponse(_ record: AssistantImageUploadRecord, api: APIClient) throws -> AssistantItems<AssistantMessage> {
        guard isActive(for: api), let owner, belongs(record, to: owner), record.state == .completed else { throw CancellationError() }
        let response = try AssistantImageUploadResponse.decode(storage.response(record.id), conversationID: record.conversationID)
        finishActivity(record.id, response: response)
        return response
    }

    func upload(_ submission: AssistantImageSubmission, conversationID: String, api: APIClient) async throws -> AssistantItems<AssistantMessage> {
        let operation = epoch
        let ticket = cancellationTickets[conversationID] ?? UUID()
        cancellationTickets[conversationID] = ticket
        start()
        await restoring?.value
        guard operation == epoch, cancellationTickets[conversationID] == ticket else { throw CancellationError() }
        guard loaded, let session, isActive(for: api), let owner else { throw APIError.credentialStorage }
        var record: AssistantImageUploadRecord
        if let existing = visibleRecords(for: api).first(where: { $0.conversationID == conversationID && $0.requestID == submission.requestID }) {
            record = existing
            guard try storage.submission(record).body == submission.body else { throw APIError.invalidResponse }
            if record.state == .completed { return try completedResponse(record, api: api) }
            if record.state == .rejected { throw failure(record) }
        } else {
            guard !visibleRecords(for: api).contains(where: { $0.conversationID == conversationID }) else { throw APIError.invalidResponse }
            record = AssistantImageUploadRecord(id: UUID(), ownerKey: owner.key,
                credentialFingerprint: owner.credentialFingerprint, origin: api.baseURL.absoluteString,
                conversationID: conversationID, requestID: submission.requestID)
            try storage.stage(submission, record: record)
            records[record.id] = record
        }
        let id = record.id
        if tasks[id] == nil {
            let request = try api.imageUploadRequest(conversationID: conversationID)
            let task = session.uploadTask(with: request, fromFile: storage.bodyURL(id))
            task.taskDescription = id.uuidString
            record.taskID = task.taskIdentifier; record.state = .uploading; record.percent = nil
            record.failureStatus = nil; record.failureCode = nil
            do { try storage.save(record) }
            catch { task.cancel(); throw error }
            records[id] = record; tasks[id] = task
            activity.begin(id)
            activity.update(id, phase: .uploading, percent: nil)
            changed()
            task.resume()
        }
        // View cancellation must not cancel this system-owned transfer.
        return try await withCheckedThrowingContinuation { continuation in
            waiters[id, default: []].append(continuation)
        }
    }

    func acknowledge(_ id: UUID, api: APIClient) {
        guard isActive(for: api), let record = records[id], let owner, belongs(record, to: owner),
              !record.state.isTransferring else { return }
        remove(id, endActivity: false)
    }

    func cancel(conversationID: String, api: APIClient) {
        guard isActive(for: api) else { return }
        cancellationTickets[conversationID] = UUID()
        for record in visibleRecords(for: api) where record.conversationID == conversationID { remove(record.id) }
        changed()
    }

    func deactivate(apiIdentity: UUID? = nil) {
        if let apiIdentity, owner?.apiIdentity != apiIdentity { return }
        epoch = UUID(); cancellationTickets.removeAll()
        owner = nil; api = nil
        start()
        for id in Array(records.keys) { remove(id) }
        activity.retainOnly([])
        changed()
    }

    func handleBackgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.identifier else { completion(); return }
        backgroundCompletion.receive(completion)
        start()
        if session == nil { backgroundCompletion.finish() }
    }

    fileprivate func finishedBackgroundEvents() { backgroundCompletion.finish() }

    /// Exposed internally so restoration can be exercised with a fresh coordinator in XCTest.
    func reconcileTasks() async {
        guard let session else { return }
        let existing = await session.allTasks
        var adopted = Set<UUID>()
        for task in existing {
            guard let raw = task.taskDescription, let id = UUID(uuidString: raw), let record = records[id],
                  record.state.isTransferring, record.taskID == task.taskIdentifier,
                  task.originalRequest?.httpMethod == "POST", task.state == .running,
                  let expected = try? ServerAddress.endpoint(baseURL: URL(string: record.origin)!,
                      path: AssistantPath.conversation(record.conversationID) + "/messages"),
                  task.originalRequest?.url == expected, !adopted.contains(id) else { task.cancel(); continue }
            adopted.insert(id); tasks[id] = task
        }
        for var record in Array(records.values) where record.state.isTransferring && !adopted.contains(record.id) {
            // Includes force-quit and a crash before task.resume(). Only an explicit tap may resend.
            record.state = .uncertain; record.percent = nil
            // Keep the old task ID: queued daemon completion can arrive after allTasks omits it.
            // An explicit retry replaces that task ID, fencing any later old callback.
            try? storage.save(record); records[record.id] = record
            activity.end(record.id, phase: .failed, immediately: false)
        }
        changed()
    }

    fileprivate func receive(_ response: URLResponse, task: URLSessionTask) -> Bool {
        guard let record = record(for: task) else { return false }
        do {
            let expected = try ServerAddress.endpoint(baseURL: URL(string: record.origin)!,
                path: AssistantPath.conversation(record.conversationID) + "/messages")
            _ = try AssistantImageUploadResponse.validate(response, expectedURL: expected,
                byteLimit: AssistantImageUploadStore.maximumResponseBytes)
            buffers[task.taskIdentifier] = Data()
            return true
        } catch { responseErrors[task.taskIdentifier] = error; return false }
    }

    fileprivate func receive(_ data: Data, task: URLSessionTask) {
        guard record(for: task) != nil, responseErrors[task.taskIdentifier] == nil else { return }
        let current = buffers[task.taskIdentifier]?.count ?? 0
        guard data.count <= AssistantImageUploadStore.maximumResponseBytes - current else {
            responseErrors[task.taskIdentifier] = APIError.invalidResponse
            buffers[task.taskIdentifier] = nil; task.cancel(); return
        }
        buffers[task.taskIdentifier, default: Data()].append(data)
    }

    fileprivate func progress(task: URLSessionTask, sent: Int64, expected: Int64) {
        guard var record = record(for: task), record.state.isTransferring, expected > 0, sent >= 0 else { return }
        let percent = Int(min(100, max(0, Double(sent) / Double(expected) * 100)))
        let state: AssistantImageUploadRecord.State = sent >= expected ? .recognizing : .uploading
        guard record.state != .recognizing || state == .recognizing else { return }
        // Avoid a disk write / Activity update for every small packet.
        guard record.state != state || record.percent != percent else { return }
        record.state = state; record.percent = state == .uploading ? percent : nil
        do { try storage.save(record); records[record.id] = record }
        catch { return }
        activity.update(record.id, phase: state == .recognizing ? .recognizing : .uploading, percent: record.percent)
        changed()
    }

    fileprivate func complete(task: URLSessionTask, error: Error?) {
        let taskID = task.taskIdentifier
        let data = buffers.removeValue(forKey: taskID) ?? Data()
        let validationError = responseErrors.removeValue(forKey: taskID)
        guard var record = record(for: task) else { return }
        tasks[record.id] = nil
        let result: Result<AssistantItems<AssistantMessage>, Error>
        do {
            if let validationError { throw validationError }
            if let error { throw APIError.transport(error) }
            let expected = try ServerAddress.endpoint(baseURL: URL(string: record.origin)!,
                path: AssistantPath.conversation(record.conversationID) + "/messages")
            let http = try AssistantImageUploadResponse.validate(task.response, expectedURL: expected,
                byteLimit: AssistantImageUploadStore.maximumResponseBytes)
            guard (200..<300).contains(http.statusCode) else {
                if let owner, belongs(record, to: owner), let api { try api.acceptImageUploadResponse(http, data: data) }
                throw APIError.response(status: http.statusCode, data: data)
            }
            let response = try AssistantImageUploadResponse.decode(data, conversationID: record.conversationID)
            // A malformed success must not persist a cookie. Only the still-matching API may do so.
            if let owner, belongs(record, to: owner), let api { try api.acceptImageUploadResponse(http, data: data) }
            try storage.saveResponse(data, id: record.id)
            record.state = .completed; record.percent = nil
            try storage.save(record)
            records[record.id] = record
            finishActivity(record.id, response: response)
            result = .success(response)
        } catch {
            // Unauthorized cleanup may already have removed this record and its continuations.
            guard records[record.id] != nil else { return }
            let mapped = APIError.transport(error)
            let failure = mapped as? APIError ?? APIError.invalidResponse
            record.state = (400..<500).contains(failure.status) && failure.status != 408 ? .rejected : .uncertain
            record.failureStatus = failure.status; record.failureCode = failure.code; record.percent = nil
            try? storage.save(record); records[record.id] = record
            if record.state == .rejected { try? storage.removeBody(record.id) }
            activity.end(record.id, phase: .failed, immediately: false)
            result = .failure(mapped)
        }
        let callbacks = waiters.removeValue(forKey: record.id) ?? []
        callbacks.forEach { $0.resume(with: result) }
        changed()
    }

    fileprivate func allows(_ space: URLProtectionSpace) -> Bool {
        guard space.protocol?.lowercased() == "https" else { return false }
        return records.values.contains { record in
            guard record.state.isTransferring, let origin = URL(string: record.origin) else { return false }
            return origin.host?.lowercased() == space.host.lowercased() && (origin.port ?? 443) == space.port
        }
    }

    func failure(_ record: AssistantImageUploadRecord) -> APIError {
        let code = record.failureCode ?? "REQUEST_FAILED"
        let envelope: JSONValue = .object(["error": .object(["code": .string(code)])])
        return APIError.response(status: record.failureStatus ?? 0, data: (try? JSONEncoder().encode(envelope)) ?? Data())
    }

    private func record(for task: URLSessionTask) -> AssistantImageUploadRecord? {
        guard let raw = task.taskDescription, let id = UUID(uuidString: raw), let record = records[id],
              record.taskID == task.taskIdentifier,
              record.state.isTransferring || record.state == .uncertain else { return nil }
        return record
    }

    private func finishActivity(_ id: UUID, response: AssistantItems<AssistantMessage>) {
        let ready = response.items.last?.content.card?["status"].stringValue == "pending"
        activity.end(id, phase: ready ? .readyForReview : .failed, immediately: false)
    }

    private func belongs(_ record: AssistantImageUploadRecord, to owner: AssistantImageUploadOwner) -> Bool {
        record.ownerKey == owner.key && record.credentialFingerprint == owner.credentialFingerprint
    }

    private func remove(_ id: UUID, endActivity: Bool = true) {
        tasks.removeValue(forKey: id)?.cancel()
        if let taskID = records[id]?.taskID { buffers[taskID] = nil; responseErrors[taskID] = nil }
        records[id] = nil
        try? storage.remove(id)
        if endActivity { activity.end(id, phase: .cancelled, immediately: true) }
        let callbacks = waiters.removeValue(forKey: id) ?? []
        callbacks.forEach { $0.resume(throwing: CancellationError()) }
    }

    private func changed() { revision &+= 1 }
}

/// The serial main delegate queue preserves response/data/completion ordering.
/// Background sessions automatically follow redirects (Apple platform limitation); the redirect
/// callback is defense for injected default sessions, not a guarantee for a background daemon.
private final class AssistantImageUploadDelegate: NSObject, URLSessionDataDelegate {
    @MainActor weak var coordinator: AssistantImageUploadCoordinator?

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        DispatchQueue.main.async { [weak self] in
            completionHandler(self?.coordinator?.receive(response, task: dataTask) == true ? .allow : .cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        DispatchQueue.main.async { [weak self] in self?.coordinator?.receive(data, task: dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        DispatchQueue.main.async { [weak self] in
            self?.coordinator?.progress(task: task, sent: totalBytesSent, expected: totalBytesExpectedToSend)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        DispatchQueue.main.async { [weak self] in self?.coordinator?.complete(task: task, error: error) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [weak self] in self?.coordinator?.finishedBackgroundEvents() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  self?.coordinator?.allows(challenge.protectionSpace) == true else {
                completionHandler(.cancelAuthenticationChallenge, nil); return
            }
            // Never bypass ATS or the platform's certificate/hostname validation.
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
