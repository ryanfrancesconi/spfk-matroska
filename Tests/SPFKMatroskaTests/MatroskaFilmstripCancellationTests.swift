// Copyright Ryan Francesconi. All Rights Reserved.

import CoreGraphics
import Foundation
import SPFKTesting
import Testing

@testable import SPFKMatroska

@Suite(.tags(.file), .serialized)
struct MatroskaFilmstripCancellationTests {
    private let mkv = TestBundleResources.shared.sample_mkv

    /// A superseded filmstrip must give its thread back, so a scan cancelled after its first
    /// picture returns that picture and decodes no further.
    @Test func aCancelledScanReturnsWhatItHasDecoded() async throws {
        let duration = try #require(MatroskaFile(url: mkv).duration)
        let timestamps = stride(from: 0.0, to: duration, by: duration / 4).map { $0 }
        try #require(timestamps.count >= 3)

        let url = mkv
        let task = Task.detached {
            var delivered = 0
            let images = try MatroskaVideoDecoder.cgImages(url: url, at: timestamps) { _, _ in
                delivered += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return (images.count, delivered)
        }

        let (returned, delivered) = try await task.value

        #expect(delivered == 1)
        #expect(returned == 1)
    }
}
