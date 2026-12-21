// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-matroska

import CoreGraphics
import CoreVideo
import Foundation
import SPFKVisualBase
import VideoToolbox

/// Converts an HDR track's pictures to the SDR `AVAssetImageGenerator` makes of the same stream:
/// BT.2020 primaries with the BT.709 transfer, at 16 bits.
struct HDRToneMapper {
    private let session: VTPixelTransferSession
    private let attachments: CFDictionary

    /// `nil` for a track whose container does not state a PQ or HLG transfer.
    ///
    /// - Throws: ``MatroskaVideoDecoderError/colorConversionFailed(status:)``.
    init?(track: MatroskaTrack) throws {
        guard case let .video(parameters) = track.kind,
              let color = parameters.color,
              let transfer = Self.hdrTransferFunction(of: color)
        else { return nil }

        var session: VTPixelTransferSession?
        try Self.check(VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session))
        guard let session else { throw MatroskaVideoDecoderError.colorConversionFailed(status: kVTAllocationFailedErr) }

        for (key, value) in [
            (kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_2020),
            (kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
        ] {
            try Self.check(VTSessionSetProperty(session, key: key, value: value))
        }

        self.session = session

        // HDR is BT.2020 unless the file says otherwise. Without a chroma location the conversion
        // centers the chroma, where HEVC, AV1 and VP9 put it on the left.
        attachments = [
            kCVImageBufferTransferFunctionKey: transfer,
            kCVImageBufferColorPrimariesKey: Self.name(
                color.primaries, CVColorPrimariesGetStringForIntegerCodePoint
            ) ?? kCVImageBufferColorPrimaries_ITU_R_2020,
            kCVImageBufferYCbCrMatrixKey: Self.name(
                color.matrix, CVYCbCrMatrixGetStringForIntegerCodePoint
            ) ?? kCVImageBufferYCbCrMatrix_ITU_R_2020,
            kCVImageBufferChromaLocationTopFieldKey: kCVImageBufferChromaLocation_Left,
            kCVImageBufferChromaLocationBottomFieldKey: kCVImageBufferChromaLocation_Left,
        ] as CFDictionary
    }

    /// - Throws: ``MatroskaVideoDecoderError/colorConversionFailed(status:)``.
    func sdrImage(of frame: MatroskaVideoFrame) throws -> CGImage {
        let source = frame.image

        // The decoder is given no color, so it tags the picture with a guess at SDR.
        CVBufferRemoveAttachment(source, kCVImageBufferCGColorSpaceKey)
        CVBufferSetAttachments(source, attachments, .shouldPropagate)

        var destination: CVPixelBuffer?
        try Self.check(CVPixelBufferCreate(
            nil,
            CVPixelBufferGetWidth(source),
            CVPixelBufferGetHeight(source),
            kCVPixelFormatType_64ARGB,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &destination
        ))

        guard let destination else { throw MatroskaVideoDecoderError.colorConversionFailed(status: kCVReturnAllocationFailed) }
        try Self.check(VTPixelTransferSessionTransferImage(session, from: source, to: destination))

        var image: CGImage?
        try Self.check(VTCreateCGImageFromCVPixelBuffer(destination, options: nil, imageOut: &image))

        guard let image else { throw MatroskaVideoDecoderError.colorConversionFailed(status: kVTAllocationFailedErr) }
        return image
    }

    private static func hdrTransferFunction(of color: ColorCodePoints) -> CFString? {
        guard let name = name(color.transfer, CVTransferFunctionGetStringForIntegerCodePoint),
              name == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
              || name == kCVImageBufferTransferFunction_ITU_R_2100_HLG
        else { return nil }

        return name
    }

    /// `nil` for a code point Core Video has no name for, "unspecified" included.
    private static func name(_ codePoint: Int, _ lookup: (Int32) -> Unmanaged<CFString>?) -> CFString? {
        Int32(exactly: codePoint).flatMap(lookup)?.takeUnretainedValue()
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw MatroskaVideoDecoderError.colorConversionFailed(status: status) }
    }
}
