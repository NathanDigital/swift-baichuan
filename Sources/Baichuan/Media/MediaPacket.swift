/// One item of a camera's live stream.
public enum MediaPacket: Equatable, Sendable {
  /// A description of the video that follows; the camera sends it first.
  case info(MediaInfo)

  /// One encoded video frame.
  case video(VideoFrame)

  /// One packet of encoded audio.
  case audio(AudioPacket)
}

/// What a camera says about a live stream when the stream starts.
public struct MediaInfo: Equatable, Sendable {
  /// The frame size of the video.
  public var resolution: Resolution

  /// The frame rate of the video, in frames per second.
  public var frameRate: Int

  /// Creates a description of a stream.
  public init(resolution: Resolution, frameRate: Int) {
    self.resolution = resolution
    self.frameRate = frameRate
  }
}

/// The encoding of a video frame.
public enum VideoCodec: Equatable, Sendable {
  /// H.264, also called AVC.
  case h264

  /// H.265, also called HEVC.
  case h265
}

/// One encoded video frame from a live stream.
public struct VideoFrame: Equatable, Sendable {
  /// The frame's encoding.
  public var codec: VideoCodec

  /// Whether the frame can be decoded without the frames before it.
  ///
  /// A key frame starts with the parameter sets a decoder needs, so a viewer can join the stream
  /// at any key frame.
  public var isKeyFrame: Bool

  /// The frame's time on the camera's clock for this stream.
  ///
  /// Only differences between frames mean anything. It is derived from a 32-bit microsecond
  /// counter and keeps increasing when that counter wraps.
  public var timestamp: Duration

  /// The time of day the frame was captured, in seconds since 1970, on key frames only.
  public var captureTime: UInt32?

  /// The encoded frame in Annex B form: NAL units separated by start codes.
  public var data: [UInt8]

  /// Creates a video frame.
  public init(
    codec: VideoCodec,
    isKeyFrame: Bool,
    timestamp: Duration,
    captureTime: UInt32? = nil,
    data: [UInt8]
  ) {
    self.codec = codec
    self.isKeyFrame = isKeyFrame
    self.timestamp = timestamp
    self.captureTime = captureTime
    self.data = data
  }
}

/// The encoding of an audio packet.
public enum AudioCodec: Equatable, Sendable {
  /// AAC, each packet starting with an ADTS header.
  case aac

  /// ADPCM, as the camera frames it; this library has not seen a camera send it.
  case adpcm
}

/// One packet of encoded audio from a live stream.
public struct AudioPacket: Equatable, Sendable {
  /// The packet's encoding.
  public var codec: AudioCodec

  /// The encoded audio.
  public var data: [UInt8]

  /// Creates an audio packet.
  public init(codec: AudioCodec, data: [UInt8]) {
    self.codec = codec
    self.data = data
  }
}
