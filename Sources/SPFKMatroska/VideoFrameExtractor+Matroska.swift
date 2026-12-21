// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-matroska

import CoreGraphics
import Foundation
import SPFKBase
import SPFKVideo

public extension MatroskaVideoDecoder {
    /// Stills at each of `timestamps`, from one open of the file.
    ///
    /// Opening per timestamp would cost a header parse and a decoder for every thumbnail on a
    /// filmstrip; this seeks within a single decoder instead. Timestamps are visited in ascending
    /// order for the same reason: a seek forward within a loaded file is cheap.
    ///
    /// Keyed by the *requested* timestamp rather than the frame's own, so an evenly spaced request
    /// comes back evenly spaced and a filmstrip stays visually uniform. A timestamp that yields no
    /// picture, or whose seek or decode fails, is absent rather than zero - callers already draw a
    /// gap for a missing frame. Only failing to open the file throws.
    ///
    /// A file with no index still fills the strip, by decoding on to each target: seeking is what
    /// is unavailable, not reading. This is what makes the ascending order a requirement.
    ///
    /// A cancelled task stops at the next decoded frame and returns the pictures it has.
    ///
    /// - Parameter maximumSize: longest-edge bound, preserving aspect. `nil` leaves frames at their
    ///   native size, which for a 4K film is not what a filmstrip wants.
    /// - Parameter onImage: called with each picture as it is decoded, in ascending order, on
    ///   whatever thread this runs on. Lets a caller draw a filmstrip as it fills rather than after
    ///   the whole scan.
    static func cgImages(
        url: URL,
        at timestamps: [TimeInterval],
        maximumSize: CGFloat? = nil,
        onImage: ((TimeInterval, CGImage) -> Void)? = nil
    ) throws -> [TimeInterval: CGImage] {
        guard timestamps.isEmpty == false else { return [:] }

        let decoder = try MatroskaVideoDecoder(url: url)

        var images: [TimeInterval: CGImage] = [:]

        walk(timestamps, in: url, seek: decoder.seek(to:)) { timestamp in
            guard let frame = try decoder.frame(atOrAfter: timestamp) else { return false }
            guard let image = frame.cgImage else { return true }

            let scaled = maximumSize.flatMap { image.scaledPreservingAspect(to: $0) } ?? image

            images[timestamp] = scaled
            onImage?(timestamp, scaled)
            return true
        }

        return images
    }

    /// Seeks to each of `timestamps` in ascending order and calls `body` there, until it returns
    /// `false` or the task is cancelled. A timestamp whose seek or `body` throws is passed over, and
    /// the first failure logged.
    ///
    /// Without a seek index `body` runs where the last one left off, so it must read forward to its
    /// timestamp.
    private static func walk(
        _ timestamps: some Sequence<TimeInterval>,
        in url: URL,
        seek: (TimeInterval) throws -> Void,
        _ body: (TimeInterval) throws -> Bool
    ) {
        var canSeek = true
        var hasLoggedFailure = false

        func visit(_ timestamp: TimeInterval) throws -> Bool {
            if canSeek {
                do {
                    try seek(timestamp)
                } catch MatroskaError.noSeekIndex {
                    // Asked once: every later seek fails the same way.
                    canSeek = false
                }
            }

            return try body(timestamp)
        }

        for timestamp in timestamps.sorted() {
            guard !Task.isCancelled else { return }

            do {
                do {
                    guard try visit(timestamp) else { return }
                } catch let MatroskaVideoDecoderError.decodeFailed(_, status) where canSeek && status != noErr {
                    // Seeking again starts a new session, which decodes what one carrying pictures
                    // from elsewhere in the file refused.
                    guard try visit(timestamp) else { return }
                }
            } catch {
                if !hasLoggedFailure {
                    hasLoggedFailure = true
                    Log.error("Failed to extract a Matroska frame at \(timestamp) from \(url.lastPathComponent)", error)
                }
            }
        }
    }

    /// The first decoded picture whose presentation time reaches `timestamp`.
    ///
    /// After a successful seek that is the next picture; without one it decodes forward until the
    /// target is reached, which is why callers must ask in ascending order. `nil` at the end of the
    /// stream, or once the task is cancelled.
    private func frame(atOrAfter timestamp: TimeInterval) throws -> MatroskaVideoFrame? {
        while !Task.isCancelled, let frame = try nextImage() {
            if frame.timestamp >= timestamp {
                return frame
            }
        }

        return nil
    }
}

// MARK: - Exact frames

extension MatroskaVideoDecoder {
    /// The most pictures a stream may store ahead of one shown before them: the largest reorder depth
    /// H.264 and HEVC allow.
    private static let maximumReorderDepth = 16

    /// The pictures shown at `times`, at native size and in SDR, in the order of `times`.
    ///
    /// Frames are stored in decode order, so the first one decoded past a time says nothing about
    /// which is on screen. The headers are read first to find that frame, and only it is converted.
    ///
    /// A time at or past the file's duration, or whose frame does not decode, is absent, as is every
    /// time not reached before the task is cancelled. Only failing to open the file throws.
    static func exactFrames(url: URL, at times: [TimeInterval]) throws -> [ExtractedVideoFrame] {
        guard times.isEmpty == false else { return [] }

        let decoder = try MatroskaVideoDecoder(url: url)
        let shown = try shownTimestamps(url: url, trackNumber: decoder.track.number, at: times)
        let toneMapper = try HDRToneMapper(track: decoder.track)

        var wanted = Set(shown.values)
        var pictures: [TimeInterval: CGImage] = [:]

        walk(wanted, in: url, seek: decoder.seek(to:)) { target in
            var laterCount = 0

            // Keeps any wanted picture it passes: without an index there is no going back for one
            // stored ahead of the target.
            while wanted.contains(target), laterCount <= maximumReorderDepth, !Task.isCancelled,
                  let frame = try decoder.nextImage() {
                if wanted.remove(frame.timestamp) != nil {
                    pictures[frame.timestamp] = try toneMapper?.sdrImage(of: frame) ?? frame.cgImage
                } else if frame.timestamp > target {
                    laterCount += 1
                }
            }

            return true
        }

        return times.compactMap { time in
            guard let timestamp = shown[time], let image = pictures[timestamp] else { return nil }
            return ExtractedVideoFrame(requestedTime: time, actualTime: timestamp, image: image)
        }
    }

    /// The timestamp of the frame on screen at each of `times`, keyed by time, from the container
    /// alone: the last frame at or before it, or the first frame for a time ahead of them all.
    static func shownTimestamps(
        url: URL,
        trackNumber: Int,
        at times: [TimeInterval]
    ) throws -> [TimeInterval: TimeInterval] {
        let reader = try MatroskaFrameReader(url: url)
        let duration = reader.file.duration ?? .greatestFiniteMagnitude

        var shown: [TimeInterval: TimeInterval] = [:]
        var known: [TimeInterval] = []

        func seek(to time: TimeInterval) throws {
            try reader.seek(to: time, trackNumber: trackNumber)
            known.removeAll()
        }

        walk(times.filter { $0 < duration }, in: url, seek: seek(to:)) { time in
            // A player's time is rounded to its own timescale, which can fall just short of the frame.
            let limit = time + 1e-6

            // Past this many later frames, none still to come can be shown before `time`.
            while known.count(where: { $0 > limit }) <= maximumReorderDepth, !Task.isCancelled,
                  let frame = try reader.nextFrame() {
                if frame.trackNumber == trackNumber, frame.data.isEmpty == false {
                    known.append(frame.timestamp)
                }
            }

            guard let timestamp = known.filter({ $0 <= limit }).max() ?? known.min() else { return true }

            shown[time] = timestamp
            known.removeAll { $0 < timestamp }
            return true
        }

        return shown
    }
}

public extension VideoFrameExtractor {
    /// ``SPFKVideo/VideoFrameExtractor/exactFrames(from:at:)`` with containers AVFoundation cannot
    /// open read by the demuxer. A frame of an HDR file is SDR from either.
    ///
    /// - Throws: AVFoundation's error when neither reads the file, unlike
    ///   ``framesForAnyContainer(from:at:maximumSize:onImage:)``, and `CancellationError` when the
    ///   task is cancelled.
    static func exactFramesForAnyContainer(
        from url: URL,
        at times: [TimeInterval]
    ) async throws -> [ExtractedVideoFrame] {
        do {
            return try await exactFrames(from: url, at: times)
        } catch {
            try Task.checkCancellation()

            do {
                let frames = try MatroskaVideoDecoder.exactFrames(url: url, at: times)
                try Task.checkCancellation()
                return frames
            } catch MatroskaError.notMatroska {
                throw error
            }
        }
    }

    /// Stills from any container, including the ones AVFoundation will not open.
    ///
    /// The frame-extraction counterpart to `VideoTrackReader.readAnyContainer(from:)`, and it forks
    /// the same way: AVFoundation first, the demuxer only for a file it declined. So no existing
    /// format changes path, and a caller does not ask which one answered.
    ///
    /// - Returns: images keyed by requested timestamp. Empty when nothing can read the file, which
    ///   callers already treat as "draw the strip blank". Short when the task is cancelled.
    /// - Parameter onImage: called with each picture as it is decoded. **Only the demuxer path
    ///   reports incrementally**, so a caller must still draw the returned dictionary.
    static func framesForAnyContainer(
        from url: URL,
        at timestamps: [TimeInterval],
        maximumSize: CGSize,
        onImage: (@Sendable (TimeInterval, CGImage) -> Void)? = nil
    ) async -> [TimeInterval: CGImage] {
        if let frames = try? await frames(from: url, at: timestamps, maximumSize: maximumSize),
           frames.isEmpty == false {
            return frames
        }

        let longestEdge = max(maximumSize.width, maximumSize.height)

        do {
            return try MatroskaVideoDecoder.cgImages(
                url: url,
                at: timestamps,
                maximumSize: longestEdge > 0 ? longestEdge : nil,
                onImage: onImage
            )
        } catch MatroskaError.notMatroska {
            return [:]
        } catch {
            Log.error("Failed to extract Matroska filmstrip frames for \(url.lastPathComponent)", error)
            return [:]
        }
    }
}

extension CGImage {
    /// Scaled so its longest edge is `maximumSize`, or itself when already smaller.
    ///
    /// Local rather than `SPFKUtils`'s equivalent, which takes an exact size and which this package
    /// does not depend on - the aspect arithmetic is the part worth not duplicating at call sites.
    func scaledPreservingAspect(to maximumSize: CGFloat) -> CGImage? {
        let longestEdge = CGFloat(max(width, height))

        guard longestEdge > maximumSize, longestEdge > 0 else { return self }

        let scale = maximumSize / longestEdge
        let scaledWidth = Int((CGFloat(width) * scale).rounded())
        let scaledHeight = Int((CGFloat(height) * scale).rounded())

        guard let colorSpace,
              let context = CGContext(
                  data: nil,
                  width: scaledWidth,
                  height: scaledHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return self
        }

        context.interpolationQuality = .high
        context.draw(self, in: CGRect(x: 0, y: 0, width: scaledWidth, height: scaledHeight))

        return context.makeImage()
    }
}
