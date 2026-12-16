// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi

#import <Foundation/Foundation.h>

#import "MKVFrame.h"
#import "MKVSegmentDescription.h"

NS_ASSUME_NONNULL_BEGIN

/// Walks a Matroska file's frames in stored (muxed) order, one at a time.
///
/// Clusters are parsed lazily as the walk reaches them rather than indexed up front, so opening a
/// long file costs the front of it and memory grows with what has been read rather than with the
/// file's length.
///
/// Frames arrive interleaved across tracks exactly as the muxer wrote them, which is the order a
/// player wants: audio and video for the same instant are adjacent, so playback needs no seeking
/// and no buffering of one track while scanning for the other.
@interface MKVFrameReader : NSObject

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Opens the file and parses its headers. Fails for the same reasons `MKVDemuxer` does.
- (nullable instancetype)initWithURL:(NSURL *)url error:(NSError **)error;

/// The headers, so a caller does not have to open the file twice to get both.
@property (nonatomic, readonly) MKVSegmentDescription *segmentDescription;

/// The next frame, or `nil` at a clean end of stream, including at the cut in a file
/// ``isTruncated`` describes. On failure, returns `nil` and sets `error`; every later call fails the
/// same way.
///
/// `swift_error(nonnull_error)` makes Swift throw only when `error` is set, so this imports as
/// `func nextFrame() throws -> MKVFrame?`: the ordinary end of a file stays `nil` and is not an
/// error.
- (nullable MKVFrame *)nextFrameWithError:(NSError **)error __attribute__((swift_error(nonnull_error)));

/// Whether the file ends before its segment says it does, as a crashed recording does. The walk
/// then ends cleanly after the last complete block.
@property (nonatomic, readonly) BOOL isTruncated;

/// Repositions the walk to the keyframe at or before `timeNanoseconds` on `trackNumber`.
///
/// Uses the file's `Cues` index, so the cost is a lookup and one cluster read rather than a scan -
/// which is the difference between a poster frame being free and it costing an hour of decoding on
/// a feature film.
///
/// Subsequent ``nextFrameWithError:`` calls resume from there and still return **every** track's frames, so a
/// caller that wants only one track filters as it did before. Seeking to a keyframe of one track
/// lands mid-GOP for another, which is why the track has to be named.
///
/// Returns `NO` when the file carries no index. When no cue point names the track, another track's
/// cue point is used and this track's frames resume at its next keyframe.
- (BOOL)seekToTimeNanoseconds:(long long)timeNanoseconds
                  trackNumber:(long long)trackNumber
                        error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
