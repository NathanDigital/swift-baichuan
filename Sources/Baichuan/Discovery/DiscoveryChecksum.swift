/// The checksum carried by BcUDP discovery datagrams.
///
/// It is the bit-reflected CRC-32 (polynomial `0xedb88320`) with the register starting at zero
/// and no final inversion, which is not the variant zlib computes.
enum DiscoveryChecksum {
  private static let table: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)
    for _ in 0..<8 {
      value = value & 1 == 1 ? (value >> 1) ^ 0xedb8_8320 : value >> 1
    }
    return value
  }

  /// Returns the checksum of `bytes`.
  static func checksum(of bytes: some Sequence<UInt8>) -> UInt32 {
    var register: UInt32 = 0
    for byte in bytes {
      register = table[Int((register ^ UInt32(byte)) & 0xff)] ^ (register >> 8)
    }
    return register
  }
}
