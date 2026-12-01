import Testing

@testable import Baichuan

@Suite struct BcMediaParserTests {
  @Test func parsesTheCamerasPackets() {
    var parser = BcMediaParser()
    #expect(parser.append(MediaFixtures.stream.flatMap { $0 }) == MediaFixtures.packets)
  }

  @Test(arguments: [1, 2, 3, 7, 24, 31, 1024, 1330, 10_000])
  func assemblesPacketsFromAnySlicing(sliceLength: Int) {
    let stream = MediaFixtures.stream.flatMap { $0 }
    var parser = BcMediaParser()
    var packets: [MediaPacket] = []
    for start in stride(from: 0, to: stream.count, by: sliceLength) {
      packets += parser.append(Array(stream[start..<min(start + sliceLength, stream.count)]))
    }
    #expect(packets == MediaFixtures.packets)
  }

  @Test func readsH265AndTheOtherFrameMagics() {
    var parser = BcMediaParser()
    let packets = parser.append(
      MediaFixtures.frame(
        magic: "90dc", codec: "H265", timestamp: 10, extra: [1, 0, 0, 0], data: [1, 2, 3])
        + MediaFixtures.frame(
          magic: "31dc", codec: "H265", timestamp: 20, data: [4, 5, 6, 7, 8, 9, 10, 11]))
    #expect(
      packets == [
        .video(
          VideoFrame(
            codec: .h265, isKeyFrame: true, timestamp: .microseconds(10), captureTime: 1,
            data: [1, 2, 3])),
        .video(
          VideoFrame(
            codec: .h265, isKeyFrame: false, timestamp: .microseconds(20),
            data: [4, 5, 6, 7, 8, 9, 10, 11])),
      ])
  }

  @Test func readsAnADPCMPacket() {
    var parser = BcMediaParser()
    let packet = Array("01wb".utf8) + [4, 0, 4, 0] + [0, 1, 2, 3] + [0, 0, 0, 0]
    #expect(parser.append(packet) == [.audio(AudioPacket(codec: .adpcm, data: [0, 1, 2, 3]))])
  }

  @Test func keepsTimestampsIncreasingWhenTheCounterWraps() {
    var parser = BcMediaParser()
    let stream =
      MediaFixtures.frame(timestamp: .max - 10, data: [1])
      + MediaFixtures.frame(timestamp: 56, data: [2])
      + MediaFixtures.frame(timestamp: 66_723, data: [3])
    let timestamps = parser.append(stream).compactMap { packet -> Duration? in
      if case .video(let frame) = packet { frame.timestamp } else { nil }
    }
    #expect(
      timestamps == [
        .microseconds(Int64(UInt32.max) - 10), .microseconds(Int64(UInt32.max) + 57),
        .microseconds(Int64(UInt32.max) + 66_724),
      ])
  }

  @Test func doesNotTreatASmallBackwardStepAsAWrap() {
    var parser = BcMediaParser()
    let stream =
      MediaFixtures.frame(timestamp: 1000, data: [1])
      + MediaFixtures.frame(timestamp: 900, data: [2])
    let timestamps = parser.append(stream).compactMap { packet -> Duration? in
      if case .video(let frame) = packet { frame.timestamp } else { nil }
    }
    #expect(timestamps == [.microseconds(1000), .microseconds(900)])
  }

  @Test func skipsBytesThatAreNotAPacket() {
    var parser = BcMediaParser()
    let noise: [UInt8] = [0xff, 0x00, 0x31, 0x30, 0x30, 0x7f]
    #expect(
      parser.append(noise + MediaFixtures.info + noise + MediaFixtures.audio) == [
        MediaFixtures.packets[0], MediaFixtures.packets[2],
      ])
  }

  /// An info packet whose header size is not 32.
  static let wrongInfoSize: [UInt8] =
    Array("1002".utf8) + [33, 0, 0, 0] + [UInt8](repeating: 0, count: 24)
  /// A frame with an unknown codec.
  static let unknownCodec: [UInt8] = MediaFixtures.frame(
    codec: "H266", timestamp: 1, data: [1, 2, 3])
  /// A frame announcing more than the limit.
  static let oversizedFrame: [UInt8] =
    Array("00dcH264".utf8) + [0x01, 0x00, 0x40, 0x00] + [UInt8](repeating: 0, count: 12)
  /// A frame announcing an extra header beyond the limit.
  static let oversizedExtraHeader: [UInt8] =
    Array("00dcH264".utf8) + [1, 0, 0, 0] + [0x01, 0x04, 0x00, 0x00]
    + [UInt8](repeating: 0, count: 8)
  /// An audio packet whose two sizes disagree.
  static let mismatchedAudioSizes: [UInt8] =
    Array("05wb".utf8) + [4, 0, 5, 0] + [0, 1, 2, 3, 0, 0, 0, 0]

  @Test(arguments: [
    wrongInfoSize, unknownCodec, oversizedFrame, oversizedExtraHeader, mismatchedAudioSizes,
  ])
  func rejectsAMalformedPacketAndFindsTheNext(malformed: [UInt8]) {
    var parser = BcMediaParser()
    #expect(parser.append(malformed + MediaFixtures.deltaFrame) == [MediaFixtures.packets[3]])
  }

  @Test func waitsForTheRestOfAPacket() {
    var parser = BcMediaParser()
    #expect(parser.append(Array(MediaFixtures.keyFrame.dropLast())).isEmpty)
    #expect(parser.append([0]) == [MediaFixtures.packets[1]])
  }

  @Test func survivesArbitraryBytesAndStillFindsTheNextPacket() {
    var generator = SystemRandomNumberGenerator()
    let magics = ["1002", "00dc", "01dc", "05wb", "01wb"].map { Array($0.utf8) }
    for _ in 0..<300 {
      var parser = BcMediaParser()
      var noise = (0..<Int.random(in: 0...120, using: &generator)).map { _ in
        UInt8.random(in: .min ... .max, using: &generator)
      }
      if noise.count >= 4, let magic = magics.randomElement(using: &generator) {
        noise.replaceSubrange(0..<4, with: magic)
      }
      _ = parser.append(noise)
      // Whatever came before, a run of intact packets longer than any pending payload gets through.
      let run = Array(repeating: MediaFixtures.audio, count: 150).flatMap { $0 }
      #expect(parser.append(run).contains(MediaFixtures.packets[2]))
    }
  }
}
