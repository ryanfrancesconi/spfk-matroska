// Copyright Ryan Francesconi. All Rights Reserved.

import CoreGraphics
import Foundation
import os
import SPFKTesting
import Testing

@testable import SPFKMatroska

/// The decode runs synchronously and unadmitted on whatever thread calls it. If it waited on Dispatch work
/// that needs a thread of its own, more concurrent decodes than there are cooperative threads would never
/// finish. Each case starts that many and requires every one to finish. The overlap reached is printed, not
/// asserted, since a loaded machine need not run every decode at once.
@Suite(.tags(.file, .exclusive), .serialized)
struct MatroskaVideoDecoderConcurrencyTests {
    private static var callCount: Int { ProcessInfo.processInfo.activeProcessorCount + 2 }

    /// Runs `body` from `callCount` task-group children at once, `repeats` times each, and returns how many
    /// finished and the most that were inside `body` together.
    private func decodeConcurrently(
        _ what: String,
        repeats: Int = 8,
        body: @escaping @Sendable () throws -> Bool
    ) async throws -> (finished: Int, peak: Int) {
        let count = Self.callCount
        let watchdog = DecodeWatchdog(seconds: 60, message: "\(count) concurrent \(what) decodes never finished")
        defer { watchdog.cancel() }

        let inFlight = OSAllocatedUnfairLock(initialState: (current: 0, peak: 0))

        let finished = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0 ..< count {
                group.addTask {
                    var decoded = true

                    for _ in 0 ..< repeats {
                        inFlight.withLock {
                            $0.current += 1
                            $0.peak = max($0.peak, $0.current)
                        }
                        defer { inFlight.withLock { $0.current -= 1 } }

                        decoded = try body() && decoded
                    }

                    return decoded
                }
            }

            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }

        let peak = inFlight.withLock { $0.peak }
        print("\(what): \(finished) of \(count) finished, peak \(peak) at once on \(ProcessInfo.processInfo.activeProcessorCount) cores")
        return (finished, peak)
    }

    private func expectAllFinished(_ result: (finished: Int, peak: Int)) {
        #expect(result.finished == Self.callCount)
    }

    @Test(arguments: [TestBundleResources.shared.sample_mkv, TestBundleResources.shared.sample_webm])
    func morePosterDecodesThanCoresAllFinish(url: URL) async throws {
        try await expectAllFinished(decodeConcurrently("poster \(url.lastPathComponent)") {
            MatroskaVideoDecoder.posterCGImage(url: url) != nil
        })
    }

    /// The filmstrip path: one decoder, a seek and a decode per timestamp.
    @Test(arguments: [TestBundleResources.shared.sample_mkv, TestBundleResources.shared.sample_webm])
    func moreFilmstripScansThanCoresAllFinish(url: URL) async throws {
        let timestamps: [TimeInterval] = [0, 0.4, 0.8, 1.2, 1.6]

        try await expectAllFinished(decodeConcurrently("filmstrip \(url.lastPathComponent)") {
            try MatroskaVideoDecoder.cgImages(url: url, at: timestamps).isEmpty == false
        })
    }

    /// Every picture in the file, so each thread spends its time inside the decode call.
    @Test(arguments: [TestBundleResources.shared.sample_mkv, TestBundleResources.shared.sample_webm])
    func moreWholeTrackDecodesThanCoresAllFinish(url: URL) async throws {
        try await expectAllFinished(decodeConcurrently("whole-track \(url.lastPathComponent)") {
            let decoder = try MatroskaVideoDecoder(url: url)
            var frames = 0

            while try decoder.nextImage() != nil {
                frames += 1
            }

            return frames > 0
        })
    }
}

/// Stops the process when not cancelled in time. A plain `Thread`, because a deadlocked cooperative pool
/// cannot run the task a Swift Testing time limit would need.
private final class DecodeWatchdog: Sendable {
    private let isCancelled = OSAllocatedUnfairLock(initialState: false)

    init(seconds: TimeInterval, message: String) {
        let isCancelled = isCancelled

        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: seconds)
            guard !isCancelled.withLock({ $0 }) else { return }
            fatalError("Deadlock: \(message)")
        }
    }

    func cancel() {
        isCancelled.withLock { $0 = true }
    }
}
