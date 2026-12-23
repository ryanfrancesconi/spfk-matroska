# spfk-matroska

Matroska and WebM support for macOS and iOS, which AVFoundation does not open. It reads a file's tracks,
returns compressed frames as sample buffers, and decodes video through VideoToolbox. Parsing is
built on [spfk-mkvparser](https://github.com/ryanfrancesconi/spfk-mkvparser); no codec is vendored.

## Features

- `VideoTrackReader.readAnyContainer(from:)`, `AudioTrackReader.readAnyContainer(from:)`,
  `VideoFrameExtractor.framesForAnyContainer` (filmstrips) and
  `VideoFrameExtractor.exactFramesForAnyContainer` (full-size stills) try AVFoundation first and fall back to the Matroska
  demuxer, returning the same [spfk-video](https://github.com/ryanfrancesconi/spfk-video) types.
  A full-size still of an HDR video is returned in SDR, as AVFoundation does
- `MatroskaTrack.makeAudioStreamBasicDescription()` derives an audio track's stream description
  from the track itself

## Concurrency

Swift 6 language mode with strict concurrency checking. `MatroskaFile` and `MatroskaTrack` are
`Sendable` values. `MatroskaFrameReader` and `MatroskaVideoDecoder` are not `Sendable`: each holds a
position in the file, so open one per walk. `MatroskaSampleBufferReader` is `Sendable`, so a feed
task can drive it: a read holds its lock for the whole batch, and a seek from another task waits
for that batch to finish. Decoding is synchronous, so the Matroska fallback of
`framesForAnyContainer` runs on the calling task; a cancelled task stops at the next decoded frame
and returns the frames it has.

## About

[Spongefork](https://spongefork.com) is a small software studio in Portland, Oregon. Founded in [1999](https://spongefork.com/history/) by musician and developer [Ryan Francesconi](https://ryanfrancesconi.com/), Spongefork began as a live audio improvisation instrument of the same name. From 2026, it returns as a home for media tools and experiments for anyone curating collections of sound, photos or video. Alongside the apps, Spongefork shares open source components on [GitHub](https://github.com/ryanfrancesconi).
