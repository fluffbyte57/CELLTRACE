import Foundation
import Vision

/// Reads text from a screenshot on this iPhone. The image is neither stored nor sent anywhere.
enum FieldTestScanner {
    static func read(_ image: Data) async throws -> FieldTestReading {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Correction would "fix" labels such as rsrp0 into words.
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(data: image).perform([request])
            let items = (request.results ?? []).compactMap { o -> ScreenText? in
                guard let text = o.topCandidates(1).first?.string else { return nil }
                // Vision measures from the bottom left.
                return ScreenText(text: text, x: o.boundingBox.minX, y: 1 - o.boundingBox.midY, height: o.boundingBox.height)
            }
            return FieldTestParser.parse(items)
        }.value
    }
}
