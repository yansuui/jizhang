import Foundation

struct BillOCRLedgerDuplicate: Decodable, Equatable, Identifiable {
    let id: String
    let date: Int64
    let amountCents: Int64
    let accountName: String
    let categoryName: String
    let note: String
}

struct BillOCRBatchDuplicate: Decodable, Equatable {
    let matchedCandidateId: String
    let matchedImageIndex: Int
}

struct BillOCRCandidateDTO: Decodable, Equatable {
    let candidateId: String
    let imageIndex: Int
    let type: Int?
    let amountCents: Int64?
    let date: Int64?
    let categoryId: String?
    let accountId: String?
    let note: String
    let tags: [String]
    let isRefundCandidate: Bool
    let missing: [String]
    let duplicateInBatch: BillOCRBatchDuplicate?
    let ledgerDuplicates: [BillOCRLedgerDuplicate]
    let defaultSelected: Bool
    var categorySuggested: Bool? = nil
}

struct BillOCRImageResultDTO: Decodable, Equatable {
    let imageIndex: Int
    let status: String
    let extractedCount: Int
    let errorCode: String?
    let errorMessage: String?
}

struct BillOCRParseResponse: Decodable, Equatable {
    let items: [BillOCRCandidateDTO]
    let imageResults: [BillOCRImageResultDTO]
    let totalExtracted: Int
}

/// Pluggable parser boundary so on-device FoundationModels can be added later without changing OCR or UI.
@MainActor
protocol BillOCRParser {
    func parse(images: [BillOCRImagePayload], timeZone: String) async throws -> BillOCRParseResponse
}

@MainActor
struct ServerAIBillOCRParser: BillOCRParser {
    let api: APIClient

    func parse(images: [BillOCRImagePayload], timeZone: String) async throws -> BillOCRParseResponse {
        let encodedImages: [JSONValue] = images.map { item in
            .object([
                "index": .integer(Int64(item.index)),
                "ocrText": .string(item.ocrText),
                "sourceHint": .string(item.sourceHint.rawValue),
            ])
        }
        let body: JSONValue = .object([
            "images": .array(encodedImages),
            "timeZone": .string(timeZone),
        ])
        return try await api.request("/ai/bill-ocr/parse", method: "POST", body: body)
    }
}

struct BillBatchCreateItem: Equatable {
    let type: LedgerBillKind
    let amountCents: Int64
    let categoryId: String
    let accountId: String
    let date: Int64
    let note: String
    let tags: [String]
    let fundPurpose: LedgerPurpose?

    func toJSON() -> JSONValue {
        var obj: [String: JSONValue] = [
            "type": .integer(Int64(type.rawValue)),
            "amountCents": .integer(amountCents),
            "categoryId": .string(categoryId),
            "accountId": .string(accountId),
            "date": .integer(date),
            "note": .string(note),
            "tags": .array(tags.map(JSONValue.string)),
        ]
        if type == .expense, let fundPurpose {
            obj["fundPurpose"] = .string(fundPurpose.rawValue)
        }
        return .object(obj)
    }
}

struct BillBatchCommitResponse: Decodable, Equatable {
    let operationId: String
    let count: Int
}

@MainActor
protocol BillBatchCommitClient {
    func commit(operationId: String, items: [BillBatchCreateItem]) async throws -> BillBatchCommitResponse
}

@MainActor
struct ServerBillBatchCommitClient: BillBatchCommitClient {
    let api: APIClient

    func commit(operationId: String, items: [BillBatchCreateItem]) async throws -> BillBatchCommitResponse {
        let body: JSONValue = .object([
            "operationId": .string(operationId),
            "items": .array(items.map { $0.toJSON() }),
        ])
        return try await api.request("/transactions/batch", method: "POST", body: body)
    }
}
