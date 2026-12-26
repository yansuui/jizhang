import Foundation

struct AssistantImageUploadRecord: Codable, Equatable, Identifiable {
    enum State: String, Codable {
        case staged, uploading, recognizing, completed, uncertain, rejected
        var isTransferring: Bool { self == .staged || self == .uploading || self == .recognizing }
    }

    let id: UUID
    let ownerKey: String
    let credentialFingerprint: String
    let origin: String
    let conversationID: String
    let requestID: String
    var taskID: Int?
    var state: State = .staged
    var percent: Int?
    var failureStatus: Int?
    var failureCode: String?

    var isValid: Bool {
        ownerKey.count == 64 && credentialFingerprint.count == 64 &&
        ownerKey.allSatisfy(\.isHexDigit) && credentialFingerprint.allSatisfy(\.isHexDigit) &&
        (try? ServerAddress.parse(origin))?.absoluteString == origin &&
        !conversationID.isEmpty && conversationID.utf16.count <= 200 &&
        !requestID.isEmpty && requestID.utf16.count <= 120 &&
        (taskID == nil || taskID! > 0) && (percent == nil || (0...100).contains(percent!)) &&
        (failureCode?.utf16.count ?? 0) <= 80
    }
}

/// Only random local UUIDs name files. The manifest has no cookie, prompt or image bytes.
/// File protection permits a system transfer after the first unlock, including subsequent locking.
@MainActor
final class AssistantImageUploadStore {
    static let maximumBodyBytes = 3 * 1_024 * 1_024
    nonisolated static let maximumResponseBytes = 32 * 1_024 * 1_024
    static let fileProtectionType: FileProtectionType = .completeUntilFirstUserAuthentication
    static let protectedWritingOptions: Data.WritingOptions = [
        .atomic,
        .completeFileProtectionUntilFirstUserAuthentication
    ]
    let directory: URL
    private let files = FileManager.default

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jizhang/AssistantImageUploads", isDirectory: true)
    }

    func load() throws -> [AssistantImageUploadRecord] {
        guard files.fileExists(atPath: directory.path) else { return [] }
        let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "json" }
        guard urls.count <= 100 else { throw APIError.invalidResponse }
        return try urls.map { url in
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 8_192 else {
                throw APIError.invalidResponse
            }
            let record = try JSONDecoder().decode(AssistantImageUploadRecord.self, from: Data(contentsOf: url))
            guard record.id == id, record.isValid else { throw APIError.invalidResponse }
            return record
        }
    }

    func stage(_ submission: AssistantImageSubmission, record: AssistantImageUploadRecord) throws {
        guard record.isValid, record.requestID == submission.requestID,
              submission.text.utf16.count <= 2_000,
              !submission.file.data.isEmpty, submission.file.data.count <= 2 * 1_024 * 1_024,
              ["image/jpeg", "image/png"].contains(submission.file.contentType) else { throw APIError.invalidResponse }
        let data = try JSONEncoder().encode(submission.body)
        guard data.count <= Self.maximumBodyBytes else { throw AssistantImageError.invalidSize }
        try protectedWrite(data, to: bodyURL(record.id))
        do { try save(record) }
        catch { try? remove(record.id); throw error }
    }

    func save(_ record: AssistantImageUploadRecord) throws {
        guard record.isValid else { throw APIError.invalidResponse }
        try protectedWrite(JSONEncoder().encode(record), to: url(record.id, "json"))
    }

    func submission(_ record: AssistantImageUploadRecord) throws -> AssistantImageSubmission {
        let data = try boundedRead(bodyURL(record.id), maximum: Self.maximumBodyBytes)
        let value = try JSONDecoder().decode(JSONValue.self, from: data)
        let image = value["attachment"]
        guard value["clientRequestId"].stringValue == record.requestID,
              let text = value["text"].stringValue, text.utf16.count <= 2_000,
              image["kind"].stringValue == "image", let name = image["fileName"].stringValue,
              let type = image["contentType"].stringValue, ["image/jpeg", "image/png"].contains(type),
              let base64 = image["fileBase64"].stringValue, let bytes = Data(base64Encoded: base64),
              !bytes.isEmpty, bytes.count <= 2 * 1_024 * 1_024 else { throw APIError.invalidResponse }
        return AssistantImageSubmission(requestID: record.requestID,
            file: AssistantImageFile(name: name, data: bytes, contentType: type), text: text)
    }

    func saveResponse(_ data: Data, id: UUID) throws {
        guard !data.isEmpty, data.count <= Self.maximumResponseBytes else { throw APIError.invalidResponse }
        try protectedWrite(data, to: url(id, "response"))
    }

    func response(_ id: UUID) throws -> Data {
        try boundedRead(url(id, "response"), maximum: Self.maximumResponseBytes)
    }

    func bodyURL(_ id: UUID) -> URL { url(id, "body") }

    func removeBody(_ id: UUID) throws { try removeFile(bodyURL(id)) }

    func remove(_ id: UUID) throws {
        for suffix in ["body", "response", "json"] { try removeFile(url(id, suffix)) }
    }

    /// A crash between staging the body and its manifest must not leave an image forever.
    func removeOrphans(keeping ids: Set<UUID>) throws {
        guard files.fileExists(atPath: directory.path) else { return }
        for file in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            guard ["body", "response", "json"].contains(file.pathExtension),
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !ids.contains(id) else { continue }
            try files.removeItem(at: file)
        }
    }

    private func url(_ id: UUID, _ suffix: String) -> URL {
        directory.appendingPathComponent(id.uuidString + "." + suffix, isDirectory: false)
    }

    private func boundedRead(_ url: URL, maximum: Int) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size > 0, size <= maximum else { throw APIError.invalidResponse }
        let data = try Data(contentsOf: url)
        guard data.count <= maximum else { throw APIError.invalidResponse }
        return data
    }

    private func protectedWrite(_ data: Data, to destination: URL) throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: Self.fileProtectionType])
        var folder = directory
        var options = URLResourceValues(); options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        try data.write(to: destination, options: Self.protectedWritingOptions)
        var file = destination
        try file.setResourceValues(options)
    }

    private func removeFile(_ url: URL) throws {
        if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
    }
}
