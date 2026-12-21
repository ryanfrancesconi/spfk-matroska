// Copyright Ryan Francesconi. All Rights Reserved.

import Foundation
import SPFKTesting
import SPFKVideo
import Testing

@testable import SPFKMatroska

/// `sample.mkv` stores B-frames, so the first picture decoded past a time is often not the one shown.
@Suite(.tags(.file), .serialized)
struct MatroskaExactFrameTests {
    private let mkv = TestBundleResources.shared.sample_mkv

    /// Every frame's timestamp, in the order they are shown.
    private func displayOrder(_ url: URL) throws -> [TimeInterval] {
        let reader = try MatroskaFrameReader(url: url)
        let track = try #require(reader.file.videoTrack)
        return try reader.allFrames(ofTrack: track.number).map(\.timestamp).sorted()
    }

    /// A time inside a frame's interval gives that frame, at its start and just before its end.
    @Test func returnsTheFrameShownAtEachTime() async throws {
        let shown = try displayOrder(mkv)
        let intervals = zip(shown, shown.dropFirst())
        let times = intervals.flatMap { [$0, $0 + ($1 - $0) * 0.9] }

        let frames = try await VideoFrameExtractor.exactFramesForAnyContainer(from: mkv, at: times.reversed())

        #expect(frames.map(\.requestedTime) == times.reversed())
        #expect(frames.map(\.actualTime) == shown.dropLast().flatMap { [$0, $0] }.reversed())
        #expect(frames.allSatisfy { $0.image.width == 160 && $0.image.height == 120 })
    }

    /// Every frame of an open-GOP file is reachable, the ones stored after the keyframe that follows
    /// them included.
    @Test(arguments: [TestBundleResources.shared.sample_opengop_mkv, TestBundleResources.shared.sample_opengop_h264_mkv])
    func reachesEveryFrameOfAnOpenGOPFile(url: URL) throws {
        let shown = try displayOrder(url)

        #expect(try MatroskaVideoDecoder.exactFrames(url: url, at: shown).map(\.actualTime) == shown)
    }

    /// The picture is the one its time names, not only labeled so.
    @Test func thePictureMatchesItsTime() throws {
        let decoder = try MatroskaVideoDecoder(url: mkv)
        var expected: [TimeInterval: Data] = [:]

        while let frame = try decoder.nextImage() {
            expected[frame.timestamp] = frame.cgImage?.dataProvider?.data as Data?
        }

        for frame in try MatroskaVideoDecoder.exactFrames(url: mkv, at: [0.1, 0.13, 0.7, 1.6]) {
            #expect(frame.image.dataProvider?.data as Data? == expected[frame.actualTime])
        }
    }

    /// Without an index nothing can be decoded twice, so a frame stored ahead of an earlier target
    /// has to be kept when it goes by.
    @Test func readsAFileWithNoSeekIndex() throws {
        let url = try unindexedCopy()
        defer { try? FileManager.default.removeItem(at: url) }

        let shown = try displayOrder(mkv)
        let frames = try MatroskaVideoDecoder.exactFrames(url: url, at: shown)

        #expect(frames.map(\.actualTime) == shown)
    }

    /// The first frame of this file starts after 0, and a player shows it from the start.
    @Test func aTimeBeforeTheFirstFrameGivesTheFirst() throws {
        let first = try #require(try displayOrder(mkv).first)
        try #require(first > 0)

        #expect(try MatroskaVideoDecoder.exactFrames(url: mkv, at: [0]).map(\.actualTime) == [first])
    }

    @Test func aTimePastTheEndIsAbsent() throws {
        let duration = try #require(MatroskaFile(url: mkv).duration)
        let frames = try MatroskaVideoDecoder.exactFrames(url: mkv, at: [duration + 1, .infinity, 0.5])
        #expect(frames.map(\.requestedTime) == [0.5])
    }

    @Test func aFileNeitherReaderOpensThrows() async {
        await #expect(throws: (any Error).self) {
            try await VideoFrameExtractor.exactFramesForAnyContainer(from: TestBundleResources.shared.tabla_wav, at: [0])
        }
    }

    /// `mkv` with its `Cues` element, and the `SeekHead` entry naming it, given IDs no reader knows.
    private func unindexedCopy() throws -> URL {
        var data = try Data(contentsOf: mkv)
        let cuesID = Data([0x1C, 0x53, 0xBB, 0x6B])

        while let range = data.range(of: cuesID) {
            data.replaceSubrange(range, with: [0x1C, 0x53, 0xBB, 0x6A])
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mkv")
        try data.write(to: url)

        let reader = try MatroskaFrameReader(url: url)
        let track = try #require(reader.file.videoTrack)
        #expect(throws: MatroskaError.noSeekIndex(url)) { try reader.seek(to: 1, trackNumber: track.number) }

        return url
    }
}
