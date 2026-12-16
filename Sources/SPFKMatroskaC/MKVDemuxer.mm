// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi

#import "MKVDemuxer.h"
#import "MKVDescription+Internal.h"

NSErrorDomain const MKVErrorDomain = @"com.spongefork.matroska";

NSError *MKV::makeError(MKVError code, NSURL *url, NSString *reason) {
    return [NSError errorWithDomain:MKVErrorDomain
                               code:code
                           userInfo:@{
                               NSLocalizedDescriptionKey : reason,
                               NSURLErrorKey : url,
                           }];
}

MKVSegmentDescription *_Nullable MKV::makeSegmentDescription(mkvparser::Segment *segment,
                                                             NSString *docType,
                                                             NSURL *url,
                                                             NSError **error) {
    const mkvparser::SegmentInfo *info = segment->GetInfo();

    if (info == nullptr) {
        if (error != nullptr) {
            *error = MKV::makeError(MKVErrorMalformedSegment, url, @"Segment states no info.");
        }
        return nil;
    }

    const mkvparser::Tracks *tracks = segment->GetTracks();
    const unsigned long trackCount = tracks == nullptr ? 0 : tracks->GetTracksCount();

    if (trackCount == 0) {
        if (error != nullptr) {
            *error = MKV::makeError(MKVErrorNoTracks, url, @"The file declares no tracks.");
        }
        return nil;
    }

    NSMutableArray<MKVTrackDescription *> *descriptions = [NSMutableArray arrayWithCapacity:trackCount];

    for (unsigned long index = 0; index < trackCount; index++) {
        const mkvparser::Track *track = tracks->GetTrackByIndex(index);

        // A TrackEntry the parser could not build comes back null while its siblings stay valid,
        // so skip it rather than failing the whole file.
        if (track == nullptr) {
            continue;
        }

        [descriptions addObject:[[MKVTrackDescription alloc] initWithTrack:track]];
    }

    return [[MKVSegmentDescription alloc] initWithDocType:docType info:info tracks:descriptions];
}

std::optional<MKV::OpenedSegment> MKV::openSegment(NSURL *url, NSError **error) {
    auto reader = std::make_unique<mkvparser::MkvReader>();

    if (reader->Open(url.fileSystemRepresentation) != 0) {
        if (error != nullptr) {
            *error = MKV::makeError(MKVErrorUnreadableFile, url, @"Could not open the file.");
        }
        return std::nullopt;
    }

    mkvparser::EBMLHeader header;
    long long position = 0;

    if (header.Parse(reader.get(), position) < 0) {
        if (error != nullptr) {
            *error = MKV::makeError(MKVErrorNotMatroska, url, @"Not a Matroska or WebM file.");
        }
        return std::nullopt;
    }

    NSString *docType = MKV::stringOrNil(header.m_docType) ?: @"matroska";

    mkvparser::Segment *rawSegment = nullptr;

    // Returns nonzero on failure, and only assigns the out parameter on success.
    if (mkvparser::Segment::CreateInstance(reader.get(), position, rawSegment) != 0 || rawSegment == nullptr) {
        if (error != nullptr) {
            *error = MKV::makeError(MKVErrorMalformedSegment, url, @"No readable segment.");
        }
        return std::nullopt;
    }

    std::unique_ptr<mkvparser::Segment> segment(rawSegment);

    if (segment->ParseHeaders() < 0) {
        if (error != nullptr) {
            *error = MKV::makeError(MKVErrorMalformedSegment, url, @"Malformed segment headers.");
        }
        return std::nullopt;
    }

    return OpenedSegment{std::move(reader), std::move(segment), docType};
}

@implementation MKVDemuxer

+ (nullable MKVSegmentDescription *)readSegmentDescriptionAtURL:(NSURL *)url error:(NSError **)error {
    std::optional<MKV::OpenedSegment> opened = MKV::openSegment(url, error);

    if (!opened) {
        return nil;
    }

    return MKV::makeSegmentDescription(opened->segment.get(), opened->docType, url, error);
}

@end
