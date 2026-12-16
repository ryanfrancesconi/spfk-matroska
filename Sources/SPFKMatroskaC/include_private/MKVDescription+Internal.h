// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi

// ObjC++ -- names mkvparser types, so it can only be imported from a .mm.

#import <Foundation/Foundation.h>

#import "MKVDemuxer.h"
#import "MKVFrame.h"
#import "MKVSegmentDescription.h"
#import "MKVTrackDescription.h"

#import <mkvparser/mkvparser.h>
#import <mkvparser/mkvreader.h>
#import <memory>
#import <optional>

NS_ASSUME_NONNULL_BEGIN

namespace MKV {

/// Converts a parser-owned C string, which is NULL for any element the file omits. Invalid UTF-8
/// decodes with U+FFFD, so a present element never returns nil.
NSString *_Nullable stringOrNil(const char *_Nullable value);

NSError *makeError(MKVError code, NSURL *url, NSString *reason);

/// A file opened and its segment's headers parsed.
///
/// `segment` borrows `reader`, so it is declared after it: members are destroyed in reverse order,
/// which frees the segment first.
struct OpenedSegment {
    std::unique_ptr<mkvparser::MkvReader> reader;
    std::unique_ptr<mkvparser::Segment> segment;
    NSString *docType;
};

/// Opens `url`, checks its EBML header and parses the segment's headers, which stops at the first
/// cluster, so this reads the front of the file rather than the frame data. Shared by
/// `MKVDemuxer` and `MKVFrameReader`, so both open a file the same way and fail with the same
/// errors.
std::optional<OpenedSegment> openSegment(NSURL *url, NSError **error);

/// Builds the description for an already-parsed segment. Shared so opening a file for frames and
/// opening it for headers cannot drift into reporting different things about the same file.
MKVSegmentDescription *_Nullable makeSegmentDescription(mkvparser::Segment *segment,
                                                        NSString *docType,
                                                        NSURL *url,
                                                        NSError **error);

/// The segment-relative position of the `Cues` element reachable from the SeekHead at
/// `seekHeadOffset`, following nested SeekHeads up to a fixed depth, or -1.
long long cuesOffsetInSeekHead(mkvparser::Segment *segment, long long seekHeadOffset, int depth);

} // namespace MKV

@interface MKVTrackDescription ()
- (instancetype)initWithTrack:(const mkvparser::Track *)track;

/// The bytes header stripping removed from the front of every frame, or nil when the track
/// declares no header stripping it can undo.
@property (nonatomic, readonly, copy, nullable) NSData *strippedHeader;
@end

@interface MKVSegmentDescription ()
- (instancetype)initWithDocType:(NSString *)docType
                           info:(const mkvparser::SegmentInfo *)info
                         tracks:(NSArray<MKVTrackDescription *> *)tracks;
@end

@interface MKVFrame ()
- (instancetype)initWithTrackNumber:(long long)trackNumber
                               data:(NSData *)data
               timestampNanoseconds:(long long)timestampNanoseconds
                durationNanoseconds:(long long)durationNanoseconds
                         isKeyframe:(BOOL)isKeyframe;
@end

NS_ASSUME_NONNULL_END
