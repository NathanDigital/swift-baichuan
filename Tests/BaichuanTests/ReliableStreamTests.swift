import Testing

@testable import Baichuan

@Suite struct ReliableStreamTests {
  /// A packet as the other end would send it to a stream whose local id is 10.
  static func packet(_ id: UInt32, _ payload: [UInt8], connectionID: Int32 = 10) -> [UInt8] {
    StreamDatagram.data(connectionID: connectionID, packetID: id, payload: payload).encoded()
  }

  static func acknowledgement(_ last: UInt32?, later: [Bool] = [], connectionID: Int32 = 10)
    -> [UInt8]
  {
    StreamDatagram.acknowledgement(
      connectionID: connectionID, lastPacketID: last, laterPackets: later
    ).encoded()
  }

  @Test func deliversPacketsInOrder() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    #expect(stream.receive(Self.packet(0, [1, 2])) == [1, 2])
    #expect(stream.receive(Self.packet(1, [3])) == [3])
  }

  @Test func holdsEarlyPacketsUntilTheGapFills() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    #expect(stream.receive(Self.packet(2, [3])) == [])
    #expect(stream.receive(Self.packet(1, [2])) == [])
    #expect(stream.receive(Self.packet(0, [1])) == [1, 2, 3])
    #expect(stream.receive(Self.packet(3, [4])) == [4])
  }

  @Test func ignoresDuplicatesAndOtherConnections() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    #expect(stream.receive(Self.packet(0, [1])) == [1])
    #expect(stream.receive(Self.packet(0, [9])) == [])
    #expect(stream.receive(Self.packet(2, [3])) == [])
    #expect(stream.receive(Self.packet(2, [9])) == [])
    #expect(stream.receive(Self.packet(1, [9], connectionID: 11)) == [])
    #expect(stream.receive(Self.packet(1, [2])) == [2, 3])
  }

  @Test func dropsPacketsBeyondTheReorderWindow() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    #expect(stream.receive(Self.packet(ReliableStream.reorderWindow, [9])) == [])
    #expect(stream.receive(Self.packet(.max, [9])) == [])
    #expect(stream.receive(Self.packet(ReliableStream.reorderWindow - 1, [2])) == [])
    #expect(stream.receive(Self.packet(0, [1])) == [1])
    #expect(StreamDatagram(decoding: stream.acknowledgement) != nil)
  }

  @Test func acknowledgesWhatHasArrived() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    #expect(
      StreamDatagram(decoding: stream.acknowledgement)
        == .acknowledgement(connectionID: 20, lastPacketID: nil, laterPackets: []))
    _ = stream.receive(Self.packet(0, [1]))
    _ = stream.receive(Self.packet(1, [2]))
    #expect(
      StreamDatagram(decoding: stream.acknowledgement)
        == .acknowledgement(connectionID: 20, lastPacketID: 1, laterPackets: []))
    _ = stream.receive(Self.packet(3, [4]))
    _ = stream.receive(Self.packet(5, [6]))
    #expect(
      StreamDatagram(decoding: stream.acknowledgement)
        == .acknowledgement(
          connectionID: 20, lastPacketID: 1, laterPackets: [false, true, false, true]))
  }

  @Test func limitsTheLaterPacketsItReports() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    _ = stream.receive(Self.packet(0, [1]))
    _ = stream.receive(Self.packet(900, [2]))
    guard
      case .acknowledgement(_, let last, let later)? = StreamDatagram(
        decoding: stream.acknowledgement)
    else {
      Issue.record("not an acknowledgement")
      return
    }
    #expect(last == 0)
    #expect(later.count == ReliableStream.maximumLaterPackets)
  }

  @Test func splitsWhatItSendsIntoNumberedPackets() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    let bytes = (0..<(ReliableStream.maximumPayloadLength * 2 + 5)).map {
      UInt8(truncatingIfNeeded: $0)
    }
    let first = stream.send(bytes).compactMap { StreamDatagram(decoding: $0) }
    let second = stream.send([7]).compactMap { StreamDatagram(decoding: $0) }
    #expect(
      first == [
        .data(connectionID: 20, packetID: 0, payload: Array(bytes[..<1330])),
        .data(connectionID: 20, packetID: 1, payload: Array(bytes[1330..<2660])),
        .data(connectionID: 20, packetID: 2, payload: Array(bytes[2660...])),
      ])
    #expect(second == [.data(connectionID: 20, packetID: 3, payload: [7])])
    #expect(stream.send([]).isEmpty)
  }

  @Test func resendsUntilAcknowledged() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    let sent = stream.send([1]) + stream.send([2]) + stream.send([3]) + stream.send([4])
    #expect(stream.unacknowledgedDatagrams == sent)
    _ = stream.receive(Self.acknowledgement(nil))
    #expect(stream.unacknowledgedDatagrams == sent)
    _ = stream.receive(Self.acknowledgement(0, connectionID: 11))
    #expect(stream.unacknowledgedDatagrams == sent)
    _ = stream.receive(Self.acknowledgement(0, later: [false, true]))
    #expect(stream.unacknowledgedDatagrams == [sent[1], sent[3]])
    _ = stream.receive(Self.acknowledgement(3))
    #expect(stream.unacknowledgedDatagrams.isEmpty)
  }

  @Test func twoEndsExchangeAStreamOverALossyReorderingLink() {
    var client = ReliableStream(localID: 10, remoteID: 20)
    var camera = ReliableStream(localID: 20, remoteID: 10)
    let bytes = (0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }
    var inFlight = camera.send(bytes)
    var received: [UInt8] = []
    var generator = SystemRandomNumberGenerator()
    var rounds = 0
    while received.count < bytes.count, rounds < 200 {
      rounds += 1
      inFlight.shuffle(using: &generator)
      for datagram in inFlight where Int.random(in: 0..<3, using: &generator) > 0 {
        received += client.receive(datagram)
      }
      _ = camera.receive(client.acknowledgement)
      inFlight = camera.unacknowledgedDatagrams
    }
    #expect(received == bytes)
    #expect(camera.unacknowledgedDatagrams.isEmpty)
  }

  @Test func survivesArbitraryDatagrams() {
    var stream = ReliableStream(localID: 10, remoteID: 20)
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<2000 {
      var bytes = (0..<Int.random(in: 0...48, using: &generator)).map { _ in
        UInt8.random(in: .min ... .max, using: &generator)
      }
      let magic =
        Bool.random(using: &generator)
        ? StreamDatagram.dataMagic : StreamDatagram.acknowledgementMagic
      bytes.replaceSubrange(0..<min(4, bytes.count), with: magic)
      // Receiving either uses the packet or ignores it; this test fails only by trapping.
      _ = stream.receive(bytes)
      _ = stream.acknowledgement
    }
  }
}
