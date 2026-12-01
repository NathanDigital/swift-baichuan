/// A BcUDP datagram that carries or acknowledges a slice of the BC byte stream.
enum StreamDatagram: Equatable, Sendable {
  /// A slice of the stream, numbered so the receiver can put slices in order.
  case data(connectionID: Int32, packetID: UInt32, payload: [UInt8])

  /// An acknowledgement of every packet up to `lastPacketID`, and of each later packet whose
  /// entry in `laterPackets` is `true`; `lastPacketID` is `nil` when nothing has arrived.
  case acknowledgement(connectionID: Int32, lastPacketID: UInt32?, laterPackets: [Bool])

  /// The four bytes a data datagram starts with.
  static let dataMagic: [UInt8] = [0x10, 0xcf, 0x87, 0x2a]

  /// The four bytes an acknowledgement datagram starts with.
  static let acknowledgementMagic: [UInt8] = [0x20, 0xcf, 0x87, 0x2a]

  private static let none: UInt32 = 0xffff_ffff

  /// Decodes the bytes of one UDP packet, or returns `nil` when they are neither kind or malformed.
  init?(decoding bytes: [UInt8]) {
    guard let connection = bytes.littleEndianUInt32(at: 4) else { return nil }
    let connectionID = Int32(bitPattern: connection)
    if bytes.starts(with: Self.dataMagic) {
      guard
        let packetID = bytes.littleEndianUInt32(at: 12),
        let length = bytes.littleEndianUInt32(at: 16),
        UInt64(length) == UInt64(bytes.count - 20)
      else { return nil }
      self = .data(connectionID: connectionID, packetID: packetID, payload: Array(bytes[20...]))
    } else if bytes.starts(with: Self.acknowledgementMagic) {
      guard
        let last = bytes.littleEndianUInt32(at: 16),
        let length = bytes.littleEndianUInt32(at: 24),
        UInt64(length) == UInt64(bytes.count - 28)
      else { return nil }
      self = .acknowledgement(
        connectionID: connectionID,
        lastPacketID: last == Self.none ? nil : last,
        laterPackets: bytes[28...].map { $0 == 1 }
      )
    } else {
      return nil
    }
  }

  /// Returns the bytes of the UDP packet for this datagram.
  func encoded() -> [UInt8] {
    var bytes: [UInt8]
    switch self {
    case .data(let connectionID, let packetID, let payload):
      bytes = Self.dataMagic
      bytes.reserveCapacity(20 + payload.count)
      bytes.appendLittleEndian(UInt32(bitPattern: connectionID))
      bytes.appendLittleEndian(UInt32(0))
      bytes.appendLittleEndian(packetID)
      bytes.appendLittleEndian(UInt32(truncatingIfNeeded: payload.count))
      bytes.append(contentsOf: payload)
    case .acknowledgement(let connectionID, let lastPacketID, let laterPackets):
      bytes = Self.acknowledgementMagic
      bytes.appendLittleEndian(UInt32(bitPattern: connectionID))
      bytes.appendLittleEndian(UInt32(0))
      bytes.appendLittleEndian(lastPacketID == nil ? Self.none : UInt32(0))
      bytes.appendLittleEndian(lastPacketID ?? Self.none)
      bytes.appendLittleEndian(UInt32(0))
      bytes.appendLittleEndian(UInt32(truncatingIfNeeded: laterPackets.count))
      bytes.append(contentsOf: laterPackets.map { $0 ? 1 : 0 })
    }
    return bytes
  }
}
