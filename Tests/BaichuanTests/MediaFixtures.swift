@testable import Baichuan

/// Media packets as the test camera framed them on its sub stream on 2026-12-02.
///
/// The headers and the first bytes of each payload are the camera's; the rest of each payload is
/// filler of the length the camera's header gives.
enum MediaFixtures {
  /// The info packet: 896 by 512 at 15 frames a second.
  static let info = Captures.bytes(
    fromHex: "31303032200000008003000000020000010f7e0c020a1e307e0c020a1e300000")

  /// A key frame of 21,673 bytes with an 8-byte extra header, then 7 bytes of padding.
  static let keyFrame =
    Captures.bytes(fromHex: "3030646348323634a954000008000000e49274b513000000" + "a8580f6b2a01c300")
    + keyFrameData + [UInt8](repeating: 0, count: 7)

  /// The key frame's payload: SPS, PPS and the start of an IDR slice, then filler.
  static let keyFrameData =
    Captures.bytes(
      fromHex: "0000000167640029ac1514a0e010640000000168ee3cb000000001658880020001ffec83e09cc88c")
    + filler(21673 - 40)

  /// A delta frame of 357 bytes with no extra header, then 3 bytes of padding.
  static let deltaFrame =
    Captures.bytes(fromHex: "303164634832363465010000000000005c9775b513000000")
    + deltaFrameData + [UInt8](repeating: 0, count: 3)

  /// The delta frame's payload: the start of a non-IDR slice, then filler.
  static let deltaFrameData = Captures.bytes(fromHex: "00000001219a0010") + filler(357 - 8)

  /// An AAC packet of 519 bytes, then 1 byte of padding.
  static let audio = Captures.bytes(fromHex: "3035776207020702") + audioData + [0]

  /// The AAC packet's payload: an ADTS header, then filler.
  static let audioData = Captures.bytes(fromHex: "fff1604040fffc01") + filler(519 - 8)

  /// The packets above in the order the camera sent them.
  static let stream = [info, keyFrame, audio, deltaFrame]

  /// What a parser should make of ``stream``.
  static let packets: [MediaPacket] = [
    .info(MediaInfo(resolution: Resolution(width: 896, height: 512), frameRate: 15)),
    .video(
      VideoFrame(
        codec: .h264, isKeyFrame: true, timestamp: .microseconds(3_044_315_876),
        captureTime: 1_796_167_848, data: keyFrameData)),
    .audio(AudioPacket(codec: .aac, data: audioData)),
    .video(
      VideoFrame(
        codec: .h264, isKeyFrame: false, timestamp: .microseconds(3_044_382_556),
        data: deltaFrameData)),
  ]

  /// Returns `count` bytes that are not all alike and hold no packet magic.
  static func filler(_ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: 0x80 | ($0 &* 7)) }
  }

  /// Encodes a video frame the way the camera frames one.
  static func frame(
    magic: String = "01dc", codec: String = "H264", timestamp: UInt32, extra: [UInt8] = [],
    data: [UInt8]
  ) -> [UInt8] {
    var bytes = Array(magic.utf8) + Array(codec.utf8)
    bytes.appendLittleEndian(UInt32(data.count))
    bytes.appendLittleEndian(UInt32(extra.count))
    bytes.appendLittleEndian(timestamp)
    bytes.appendLittleEndian(UInt32(19))
    bytes += extra + data
    bytes += [UInt8](repeating: 0, count: (8 - data.count % 8) % 8)
    return bytes
  }
}
