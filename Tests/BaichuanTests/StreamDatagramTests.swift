import Testing

@testable import Baichuan

@Suite struct StreamDatagramTests {
  /// The first acknowledgement the camera sent in a probe run: connection id 1635509167, packet 0.
  static let capturedAcknowledgement = Captures.bytes(
    fromHex: "20cf872a" + "afe37b61" + "00000000" + "00000000" + "00000000" + "00000000"
      + "00000000")

  @Test func decodesAnAcknowledgementInTheCamerasLayout() {
    #expect(
      StreamDatagram(decoding: Self.capturedAcknowledgement)
        == .acknowledgement(connectionID: 1_635_509_167, lastPacketID: 0, laterPackets: []))
  }

  @Test func decodesACapturedAcknowledgementWithANonZeroLatencyField() {
    let captured = Captures.bytes(
      fromHex: "20cf872aafe37b610000000000000000010000005401000000000000")
    #expect(
      StreamDatagram(decoding: captured)
        == .acknowledgement(connectionID: 1_635_509_167, lastPacketID: 1, laterPackets: []))
  }

  @Test func encodesAnAcknowledgementInTheCamerasLayout() {
    let datagram = StreamDatagram.acknowledgement(
      connectionID: 1_635_509_167, lastPacketID: 0, laterPackets: [])
    #expect(datagram.encoded() == Self.capturedAcknowledgement)
  }

  @Test func encodesNothingReceivedAsAllOnes() {
    let bytes = StreamDatagram.acknowledgement(connectionID: 5, lastPacketID: nil, laterPackets: [])
      .encoded()
    #expect(
      bytes
        == Captures.bytes(
          fromHex: "20cf872a05000000" + "00000000ffffffffffffffff" + "0000000000000000"))
    #expect(
      StreamDatagram(decoding: bytes)
        == .acknowledgement(connectionID: 5, lastPacketID: nil, laterPackets: []))
  }

  @Test func encodesDataWithItsHeader() {
    let datagram = StreamDatagram.data(
      connectionID: -2, packetID: 258, payload: [0xaa, 0xbb, 0xcc])
    let bytes = datagram.encoded()
    #expect(bytes == Captures.bytes(fromHex: "10cf872afeffffff000000000201000003000000aabbcc"))
    #expect(StreamDatagram(decoding: bytes) == datagram)
  }

  @Test func roundTripsLaterPackets() {
    let datagram = StreamDatagram.acknowledgement(
      connectionID: 7, lastPacketID: 41, laterPackets: [false, true, true, false, true])
    #expect(StreamDatagram(decoding: datagram.encoded()) == datagram)
  }

  @Test func rejectsALengthThatDisagreesWithThePayload() {
    let data = StreamDatagram.data(connectionID: 1, packetID: 0, payload: [1, 2, 3]).encoded()
    #expect(StreamDatagram(decoding: data + [0]) == nil)
    #expect(StreamDatagram(decoding: Array(data.dropLast())) == nil)
    #expect(StreamDatagram(decoding: Self.capturedAcknowledgement + [1]) == nil)
  }

  @Test func rejectsEveryTruncationAndOtherKinds() {
    let data = StreamDatagram.data(connectionID: 1, packetID: 0, payload: []).encoded()
    for length in 0..<data.count {
      #expect(StreamDatagram(decoding: Array(data.prefix(length))) == nil)
    }
    for length in 0..<Self.capturedAcknowledgement.count {
      #expect(StreamDatagram(decoding: Array(Self.capturedAcknowledgement.prefix(length))) == nil)
    }
    #expect(StreamDatagram(decoding: Captures.heartbeat) == nil)
  }
}
