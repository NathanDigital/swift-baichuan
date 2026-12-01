/// A BcUDP discovery datagram: a 20-byte header followed by obfuscated XML.
struct DiscoveryDatagram: Equatable, Sendable {
  /// Why a received datagram could not be decoded.
  enum DecodingError: Error, Equatable {
    /// The datagram is shorter than a header.
    case truncated
    /// The datagram does not start with the discovery magic.
    case wrongMagic
    /// The header's payload length disagrees with the bytes present, or exceeds the limit.
    case lengthMismatch
    /// The header's checksum disagrees with the payload.
    case checksumMismatch
    /// The decoded payload is not UTF-8.
    case invalidText
  }

  /// The four bytes every discovery datagram starts with.
  static let magic: [UInt8] = [0x3a, 0xcf, 0x87, 0x2a]

  /// The length of the header in bytes.
  static let headerLength = 20

  /// The longest payload accepted, in bytes.
  static let maximumPayloadLength = 4096

  private static let keyWords: [UInt32] = [
    0x1f2d_3c4b, 0x5a6c_7f8d, 0x3817_2e4b, 0x8271_635a,
    0x863f_1a2b, 0xa5c6_f7d8, 0x8371_e1b4, 0x17f2_d3a5,
  ]

  /// The id that ties a reply to its request and seeds the obfuscation.
  var transactionID: UInt32

  /// The XML the datagram carries, in the clear.
  var xml: String

  /// Creates a datagram carrying `xml`.
  init(transactionID: UInt32, xml: String) {
    self.transactionID = transactionID
    self.xml = xml
  }

  /// Decodes a datagram from the bytes of one UDP packet.
  init(decoding bytes: [UInt8]) throws(DecodingError) {
    guard bytes.starts(with: Self.magic) else {
      throw bytes.count < Self.magic.count ? .truncated : .wrongMagic
    }
    guard
      let length = bytes.littleEndianUInt32(at: 4),
      let transactionID = bytes.littleEndianUInt32(at: 12),
      let checksum = bytes.littleEndianUInt32(at: 16)
    else { throw .truncated }
    let payload = bytes[Self.headerLength...]
    guard payload.count <= Self.maximumPayloadLength, UInt64(length) == UInt64(payload.count) else {
      throw .lengthMismatch
    }
    guard DiscoveryChecksum.checksum(of: payload) == checksum else { throw .checksumMismatch }
    let plain = Self.obfuscate(payload, transactionID: transactionID)
    guard let xml = String(validating: plain, as: UTF8.self) else { throw .invalidText }
    self.init(transactionID: transactionID, xml: xml)
  }

  /// Returns the bytes of the UDP packet for this datagram.
  func encoded() -> [UInt8] {
    let payload = Self.obfuscate(xml.utf8, transactionID: transactionID)
    var bytes = Self.magic
    bytes.reserveCapacity(Self.headerLength + payload.count)
    bytes.appendLittleEndian(UInt32(truncatingIfNeeded: payload.count))
    bytes.appendLittleEndian(UInt32(1))
    bytes.appendLittleEndian(transactionID)
    bytes.appendLittleEndian(DiscoveryChecksum.checksum(of: payload))
    bytes.append(contentsOf: payload)
    return bytes
  }

  /// Applies the XOR keystream for `transactionID`; encoding and decoding are the same operation.
  static func obfuscate(_ bytes: some Sequence<UInt8>, transactionID: UInt32) -> [UInt8] {
    var keystream: [UInt8] = []
    keystream.reserveCapacity(32)
    for word in keyWords {
      keystream.appendLittleEndian(word &+ transactionID)
    }
    return bytes.enumerated().map { index, byte in byte ^ keystream[index % keystream.count] }
  }
}
