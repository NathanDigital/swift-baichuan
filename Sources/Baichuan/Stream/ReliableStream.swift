/// The state of one end of a BcUDP connection: what was sent and not yet acknowledged, and what
/// has arrived and in which order.
///
/// It does no I/O. It is given received packets and returns the packets to send.
struct ReliableStream: Sendable {
  /// The most stream bytes one data packet carries.
  static let maximumPayloadLength = 1330

  /// How far ahead of the next expected packet a received packet may be and still be kept.
  static let reorderWindow: UInt32 = 1024

  /// The most later packets one acknowledgement reports; the camera drops longer ones.
  static let maximumLaterPackets = 200

  /// This end's id, which the other end puts in what it sends.
  let localID: Int32

  /// The other end's id, which this end puts in what it sends.
  let remoteID: Int32

  private var nextSendID: UInt32 = 0
  private var unacknowledged: [(packetID: UInt32, datagram: [UInt8])] = []
  private var nextReceiveID: UInt32 = 0
  private var early: [UInt32: [UInt8]] = [:]

  /// Creates the state of a new connection.
  init(localID: Int32, remoteID: Int32) {
    self.localID = localID
    self.remoteID = remoteID
  }

  /// Queues `bytes` for the other end and returns the packets to send now.
  mutating func send(_ bytes: [UInt8]) -> [[UInt8]] {
    var datagrams: [[UInt8]] = []
    var start = 0
    while start < bytes.count {
      let end = min(start + Self.maximumPayloadLength, bytes.count)
      let datagram = StreamDatagram.data(
        connectionID: remoteID,
        packetID: nextSendID,
        payload: Array(bytes[start..<end])
      ).encoded()
      unacknowledged.append((nextSendID, datagram))
      datagrams.append(datagram)
      nextSendID &+= 1
      start = end
    }
    return datagrams
  }

  /// Takes in one received packet and returns the stream bytes it makes available, in order.
  mutating func receive(_ datagram: [UInt8]) -> [UInt8] {
    switch StreamDatagram(decoding: datagram) {
    case .data(let connectionID, let packetID, let payload):
      guard
        connectionID == localID, packetID >= nextReceiveID,
        packetID - nextReceiveID < Self.reorderWindow, early[packetID] == nil
      else { return [] }
      early[packetID] = payload
      var bytes: [UInt8] = []
      while let next = early.removeValue(forKey: nextReceiveID) {
        bytes.append(contentsOf: next)
        nextReceiveID &+= 1
      }
      return bytes
    case .acknowledgement(let connectionID, let lastPacketID, let laterPackets):
      guard connectionID == localID, let lastPacketID else { return [] }
      unacknowledged.removeAll { entry in
        guard entry.packetID > lastPacketID else { return true }
        let index = Int(entry.packetID - lastPacketID - 1)
        return index < laterPackets.count && laterPackets[index]
      }
      return []
    case nil:
      return []
    }
  }

  /// The acknowledgement packet that reports what has arrived so far.
  var acknowledgement: [UInt8] {
    var laterPackets: [Bool] = []
    if nextReceiveID > 0, let highest = early.keys.max() {
      let count = min(Int(highest - nextReceiveID) + 1, Self.maximumLaterPackets)
      laterPackets = (0..<count).map { early[nextReceiveID + UInt32($0)] != nil }
    }
    return StreamDatagram.acknowledgement(
      connectionID: remoteID,
      lastPacketID: nextReceiveID > 0 ? nextReceiveID - 1 : nil,
      laterPackets: laterPackets
    ).encoded()
  }

  /// The packets that were sent and have not been acknowledged, oldest first.
  var unacknowledgedDatagrams: [[UInt8]] {
    unacknowledged.map(\.datagram)
  }
}
