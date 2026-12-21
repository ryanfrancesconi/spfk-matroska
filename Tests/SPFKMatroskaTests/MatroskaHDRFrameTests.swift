// Copyright Ryan Francesconi. All Rights Reserved.

import CoreGraphics
import Foundation
import SPFKTesting
import SPFKVideo
import Testing

@testable import SPFKMatroska

/// `hlg-pattern.mkv` is the start of `hlg-pattern.mov` remuxed, so AVFoundation's own SDR frame of the
/// same picture is the reference.
@Suite(.tags(.file), .serialized)
struct MatroskaHDRFrameTests {
    private let mkv = TestBundleResources.shared.hlg_pattern_mkv
    private let mov = TestBundleResources.shared.hlg_pattern_mov

    /// H.273 transfer characteristics.
    private enum Transfer: UInt8, CaseIterable {
        case pq = 16
        case hlg = 18
    }

    @Test(arguments: Transfer.allCases)
    private func anHDRFrameLooksAsAVFoundationShowsIt(transfer: Transfer) async throws {
        let mkv = try copy(of: mkv, transfer: transfer.rawValue)
        let mov = try copy(of: mov, transfer: transfer.rawValue)

        defer {
            try? FileManager.default.removeItem(at: mkv)
            try? FileManager.default.removeItem(at: mov)
        }

        let frames = try await VideoFrameExtractor.exactFramesForAnyContainer(from: mkv, at: [0, 0.13])
        let references = try await VideoFrameExtractor.exactFrames(from: mov, at: [0, 0.13])
        try #require(frames.count == 2 && references.count == 2)

        for (frame, reference) in zip(frames, references) {
            #expect(try meanDifference(frame.image, reference.image) < 0.5)
            #expect(frame.image.bitsPerComponent == reference.image.bitsPerComponent)
            #expect(frame.image.colorSpace?.copyICCData() == reference.image.colorSpace?.copyICCData())
        }
    }

    /// The conversion follows what the container states, not the depth or the codec.
    @Test func aTenBitSDRFrameIsNotConverted() throws {
        let url = try copy(of: mkv, transfer: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let decoded = try #require(try MatroskaVideoDecoder(url: url).nextImage()?.cgImage)
        let frame = try #require(try MatroskaVideoDecoder.exactFrames(url: url, at: [0]).first)

        #expect(frame.image.dataProvider?.data == decoded.dataProvider?.data)
        #expect(frame.image.colorSpace == decoded.colorSpace)
    }

    /// Mean absolute difference per channel out of 255, in sRGB.
    private func meanDifference(_ lhs: CGImage, _ rhs: CGImage) throws -> Double {
        let left = try sRGBBytes(lhs)
        let right = try sRGBBytes(rhs)
        try #require(left.count == right.count)
        let total = zip(left, right).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(total) / Double(left.count * 3 / 4)
    }

    private func sRGBBytes(_ image: CGImage) throws -> [UInt8] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)

        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }

        return bytes
    }

    /// `url` with its stated transfer characteristics replaced, in the container's `Colour` element
    /// and in the HEVC parameter sets, which AVFoundation reads.
    private func copy(of url: URL, transfer: UInt8) throws -> URL {
        var bytes = try [UInt8](Data(contentsOf: url))
        var replaced = 0

        // BT.2020 primaries, HLG and the BT.2020 matrix, at any bit offset.
        let pattern: UInt32 = 0x09_12_09

        for index in 0 ..< bytes.count - 3 {
            for shift in 0 ..< 8 {
                let word = bytes[index ..< index + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                guard (word >> UInt32(shift)) & 0xFF_FF_FF == pattern else { continue }

                let mask = UInt32(0xFF) << UInt32(shift + 8)
                let patched = (word & ~mask) | UInt32(transfer) << UInt32(shift + 8)

                for offset in 0 ..< 4 {
                    bytes[index + offset] = UInt8(truncatingIfNeeded: patched >> UInt32(24 - offset * 8))
                }

                replaced += 1
            }
        }

        var data = Data(bytes)

        if let range = data.range(of: Data([0x55, 0xBA, 0x81, 0x12])) {
            data.replaceSubrange(range, with: [0x55, 0xBA, 0x81, transfer])
        }

        try #require(replaced > 0)

        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(url.pathExtension)
        try data.write(to: copy)
        return copy
    }
}
