import Foundation
import UIKit
import Vision

enum BillVisionOCRError: LocalizedError, Equatable {
    case emptySelection
    case noReadableText

    var errorDescription: String? {
        switch self {
        case .emptySelection: return "请先选择至少一张账单截图。"
        case .noReadableText: return "未能从所选图片中识别到有效文字，请确认截图清晰后重试。"
        }
    }
}

struct BillOCRExtractionSummary: Equatable {
    let payloads: [BillOCRImagePayload]
    let skippedImageIndices: [Int]
}

protocol BillVisionOCRProtocol {
    func extract(images: [Data], onProgress: @MainActor @escaping (Int, Int) -> Void) async throws -> BillOCRExtractionSummary
}

struct BillVisionOCR: BillVisionOCRProtocol {
    private static let longImageMinHeight = 2_600
    private static let longImageMinAspectRatio = 2.5
    private static let sliceHeight = 2_200
    private static let sliceOverlap = 220
    private static let maxSlicesPerImage = 16

    func extract(images: [Data], onProgress: @MainActor @escaping (Int, Int) -> Void) async throws -> BillOCRExtractionSummary {
        guard !images.isEmpty else { throw BillVisionOCRError.emptySelection }
        var payloads: [BillOCRImagePayload] = []
        var skipped: [Int] = []

        for (index, data) in images.enumerated() {
            try Task.checkCancellation()
            await onProgress(index, images.count)
            let work = Task.detached(priority: .userInitiated) {
                try Self.recognize(imageData: data)
            }
            let observations = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            let formatted = BillOCRLayoutFormatter.formatLines(observations)
            if formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                skipped.append(index)
            } else {
                payloads.append(BillOCRImagePayload(
                    index: index,
                    ocrText: formatted,
                    sourceHint: BillOCRLayoutFormatter.inferSourceHint(from: formatted)
                ))
            }
            await onProgress(index + 1, images.count)
        }

        if payloads.isEmpty {
            throw BillVisionOCRError.noReadableText
        }
        return BillOCRExtractionSummary(payloads: payloads, skippedImageIndices: skipped)
    }

    private static func recognize(imageData: Data) throws -> [BillOCRObservation] {
        guard let image = UIImage(data: imageData), let cgImage = normalizedCGImage(image) else {
            return []
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return [] }

        let aspect = Double(height) / Double(width)
        if height <= longImageMinHeight || aspect <= longImageMinAspectRatio {
            return try runVision(on: cgImage, yOffsetPx: 0, totalHeightPx: height)
        }

        var all: [BillOCRObservation] = []
        var y = 0
        var sliceCount = 0
        while y < height && sliceCount < maxSlicesPerImage {
            try Task.checkCancellation()
            let currentHeight = min(sliceHeight, height - y)
            let cropRect = CGRect(x: 0, y: y, width: width, height: currentHeight)
            if let slice = cgImage.cropping(to: cropRect) {
                let sliceObs = try runVision(on: slice, yOffsetPx: y, totalHeightPx: height)
                all.append(contentsOf: sliceObs)
            }
            if y + currentHeight >= height { break }
            y += max(sliceHeight - sliceOverlap, 1)
            sliceCount += 1
        }
        return all
    }

    private static func runVision(on cgImage: CGImage, yOffsetPx: Int, totalHeightPx: Int) throws -> [BillOCRObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        #if targetEnvironment(simulator)
        request.usesCPUOnly = true
        #endif

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let sliceHeight = Double(cgImage.height)
        let totalHeight = Double(totalHeightPx)
        guard let results = request.results else { return [] }
        return results.compactMap { observation in
            guard let top = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            let sliceTopY = (1.0 - box.origin.y - box.size.height) * sliceHeight
            let globalMinY = (Double(yOffsetPx) + sliceTopY) / totalHeight
            let globalHeight = (box.size.height * sliceHeight) / totalHeight
            return BillOCRObservation(
                text: top.string,
                minX: Double(box.origin.x),
                minY: globalMinY,
                width: Double(box.size.width),
                height: globalHeight,
                confidence: top.confidence
            )
        }
    }

    private static func normalizedCGImage(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard size.width > 0, size.height > 0 else { return image.cgImage }
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered.cgImage
    }
}
