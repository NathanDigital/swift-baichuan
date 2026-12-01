import Testing

@testable import Baichuan

@Suite struct DiscoveryDatagramTests {
  @Test func decodesTheCapturedConnectReply() throws {
    let datagram = try DiscoveryDatagram(decoding: Captures.connectReply)
    #expect(datagram.transactionID == 252)
    #expect(datagram.xml == Captures.connectReplyXML)
  }

  @Test func decodesACaptureWhoseTransactionIDExceedsOneByte() throws {
    let datagram = try DiscoveryDatagram(decoding: Captures.heartbeat)
    #expect(datagram.transactionID == 426)
    #expect(datagram.xml == Captures.heartbeatXML)
  }

  @Test func encodesToExactlyTheBytesTheCameraSent() {
    #expect(
      DiscoveryDatagram(transactionID: 252, xml: Captures.connectReplyXML).encoded()
        == Captures.connectReply)
    #expect(
      DiscoveryDatagram(transactionID: 426, xml: Captures.heartbeatXML).encoded()
        == Captures.heartbeat)
  }

  @Test(arguments: [UInt32(0), 1, 255, 426, 0xe0d2_c3b5, .max])
  func roundTripsUnderAnyTransactionID(transactionID: UInt32) throws {
    let datagram = DiscoveryDatagram(
      transactionID: transactionID, xml: "<P2P><C2D_HB>é</C2D_HB></P2P>")
    #expect(try DiscoveryDatagram(decoding: datagram.encoded()) == datagram)
  }

  @Test func obfuscationIsItsOwnInverse() {
    let bytes = Array(UInt8.min...UInt8.max)
    let obfuscated = DiscoveryDatagram.obfuscate(bytes, transactionID: 7)
    #expect(obfuscated != bytes)
    #expect(DiscoveryDatagram.obfuscate(obfuscated, transactionID: 7) == bytes)
  }

  @Test func rejectsEveryTruncationOfACapture() {
    for length in 0..<Captures.connectReply.count {
      #expect(throws: DiscoveryDatagram.DecodingError.self) {
        try DiscoveryDatagram(decoding: Array(Captures.connectReply.prefix(length)))
      }
    }
  }

  @Test func rejectsAShortDatagram() {
    #expect(throws: DiscoveryDatagram.DecodingError.truncated) {
      try DiscoveryDatagram(decoding: [0x3a, 0xcf])
    }
    #expect(throws: DiscoveryDatagram.DecodingError.truncated) {
      try DiscoveryDatagram(decoding: Array(Captures.connectReply.prefix(19)))
    }
  }

  @Test func rejectsAnotherMagic() {
    var bytes = Captures.connectReply
    bytes[0] = 0x10
    #expect(throws: DiscoveryDatagram.DecodingError.wrongMagic) {
      try DiscoveryDatagram(decoding: bytes)
    }
  }

  @Test func rejectsALengthThatDisagreesWithThePayload() {
    #expect(throws: DiscoveryDatagram.DecodingError.lengthMismatch) {
      try DiscoveryDatagram(decoding: Captures.connectReply + [0])
    }
    var bytes = Captures.connectReply
    bytes[4...7] = [0xff, 0xff, 0xff, 0xff]
    #expect(throws: DiscoveryDatagram.DecodingError.lengthMismatch) {
      try DiscoveryDatagram(decoding: bytes)
    }
  }

  @Test func rejectsAPayloadOverTheLimit() {
    let xml = String(repeating: "x", count: DiscoveryDatagram.maximumPayloadLength + 1)
    #expect(throws: DiscoveryDatagram.DecodingError.lengthMismatch) {
      try DiscoveryDatagram(decoding: DiscoveryDatagram(transactionID: 1, xml: xml).encoded())
    }
  }

  @Test func rejectsACorruptedPayload() {
    var bytes = Captures.connectReply
    bytes[bytes.count - 1] ^= 0x01
    #expect(throws: DiscoveryDatagram.DecodingError.checksumMismatch) {
      try DiscoveryDatagram(decoding: bytes)
    }
  }

  @Test func rejectsAPayloadThatIsNotUTF8() {
    let payload = DiscoveryDatagram.obfuscate([0xff, 0xfe], transactionID: 9)
    var bytes = DiscoveryDatagram.magic
    bytes.appendLittleEndian(UInt32(payload.count))
    bytes.appendLittleEndian(UInt32(1))
    bytes.appendLittleEndian(UInt32(9))
    bytes.appendLittleEndian(DiscoveryChecksum.checksum(of: payload))
    bytes += payload
    #expect(throws: DiscoveryDatagram.DecodingError.invalidText) {
      try DiscoveryDatagram(decoding: bytes)
    }
  }

  @Test func survivesArbitraryBytes() {
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<2000 {
      var bytes = (0..<Int.random(in: 0...64, using: &generator)).map { _ in
        UInt8.random(in: .min ... .max, using: &generator)
      }
      if Bool.random(using: &generator) {
        bytes.replaceSubrange(0..<min(4, bytes.count), with: DiscoveryDatagram.magic)
      }
      // Decoding either succeeds or throws; this test fails only by trapping.
      _ = try? DiscoveryDatagram(decoding: bytes)
    }
  }
}
