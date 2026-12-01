/// Cuts the byte stream of a live video into media packets, however the stream is sliced.
struct BcMediaParser: Sendable {
  /// The longest frame or audio payload accepted; a header announcing more is treated as corruption.
  static let maximumPayloadLength = 4 << 20

  /// The longest extra header accepted on a video frame.
  static let maximumExtraHeaderLength = 1024

  private var buffer: [UInt8] = []
  private var lastRawTimestamp: UInt32?
  private var timestampWraps: UInt64 = 0

  /// Creates a parser at the start of a stream.
  init() {}

  /// Takes in the next bytes of the stream and returns the packets they complete.
  ///
  /// Bytes that are not part of a packet are skipped up to the next thing that looks like one.
  mutating func append(_ bytes: [UInt8]) -> [MediaPacket] {
    buffer.append(contentsOf: bytes)
    var packets: [MediaPacket] = []
    var position = 0
    scan: while buffer.count - position >= 4 {
      switch packet(at: position) {
      case .frame(var frame, let rawTimestamp, let length):
        frame.timestamp = unwrapped(rawTimestamp)
        packets.append(.video(frame))
        position += length
      case .packet(let packet, let length):
        packets.append(packet)
        position += length
      case .incomplete:
        break scan
      case .notAPacket:
        position += 1
      }
    }
    buffer.removeFirst(position)
    return packets
  }

  /// Turns a frame's 32-bit microsecond time into one that keeps increasing across a wrap.
  private mutating func unwrapped(_ rawTimestamp: UInt32) -> Duration {
    if let last = lastRawTimestamp, rawTimestamp < last, last - rawTimestamp > UInt32.max / 2 {
      timestampWraps += 1
    }
    lastRawTimestamp = rawTimestamp
    return .microseconds(Int64(truncatingIfNeeded: timestampWraps << 32 | UInt64(rawTimestamp)))
  }

  private enum Outcome {
    case packet(MediaPacket, length: Int)
    case frame(VideoFrame, rawTimestamp: UInt32, length: Int)
    case incomplete
    case notAPacket
  }

  private func packet(at position: Int) -> Outcome {
    let magic = Array(buffer[position..<(position + 4)])
    let available = buffer.count - position
    if magic == Array("1001".utf8) || magic == Array("1002".utf8) {
      guard available >= 32 else { return .incomplete }
      guard
        buffer.littleEndianUInt32(at: position + 4) == 32,
        let width = buffer.littleEndianUInt32(at: position + 8),
        let height = buffer.littleEndianUInt32(at: position + 12)
      else { return .notAPacket }
      let info = MediaInfo(
        resolution: Resolution(width: Int(width), height: Int(height)),
        frameRate: Int(buffer[position + 17])
      )
      return .packet(.info(info), length: 32)
    }
    if magic[2...] == Array("dc".utf8)[...],
      (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(magic[0]),
      magic[1] == UInt8(ascii: "0") || magic[1] == UInt8(ascii: "1")
    {
      guard available >= 24 else { return .incomplete }
      let codecName = Array(buffer[(position + 4)..<(position + 8)])
      let codec: VideoCodec
      if codecName == Array("H264".utf8) {
        codec = .h264
      } else if codecName == Array("H265".utf8) {
        codec = .h265
      } else {
        return .notAPacket
      }
      guard
        let size = buffer.littleEndianUInt32(at: position + 8),
        let extra = buffer.littleEndianUInt32(at: position + 12),
        let rawTimestamp = buffer.littleEndianUInt32(at: position + 16),
        size <= UInt32(Self.maximumPayloadLength), extra <= UInt32(Self.maximumExtraHeaderLength)
      else { return .notAPacket }
      let dataStart = position + 24 + Int(extra)
      let length = 24 + Int(extra) + Self.padded(Int(size))
      guard available >= length else { return .incomplete }
      let frame = VideoFrame(
        codec: codec,
        isKeyFrame: magic[1] == UInt8(ascii: "0"),
        timestamp: .zero,
        captureTime: extra >= 4 ? buffer.littleEndianUInt32(at: position + 24) : nil,
        data: Array(buffer[dataStart..<(dataStart + Int(size))])
      )
      return .frame(frame, rawTimestamp: rawTimestamp, length: length)
    }
    let isAAC = magic == Array("05wb".utf8)
    if isAAC || magic == Array("01wb".utf8) {
      guard available >= 8 else { return .incomplete }
      guard
        let size = buffer.littleEndianUInt16(at: position + 4),
        buffer.littleEndianUInt16(at: position + 6) == size
      else { return .notAPacket }
      let length = 8 + Self.padded(Int(size))
      guard available >= length else { return .incomplete }
      let data = Array(buffer[(position + 8)..<(position + 8 + Int(size))])
      return .packet(.audio(AudioPacket(codec: isAAC ? .aac : .adpcm, data: data)), length: length)
    }
    return .notAPacket
  }

  /// Returns `length` rounded up to the multiple of eight that payloads are padded to.
  private static func padded(_ length: Int) -> Int {
    (length + 7) / 8 * 8
  }
}
