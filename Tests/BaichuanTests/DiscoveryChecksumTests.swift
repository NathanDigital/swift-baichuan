import Testing

@testable import Baichuan

@Suite struct DiscoveryChecksumTests {
  @Test func emptyInputHasChecksumZero() {
    #expect(DiscoveryChecksum.checksum(of: [UInt8]()) == 0)
  }

  @Test func matchesTheChecksumsTheCameraSent() {
    #expect(DiscoveryChecksum.checksum(of: Captures.connectReply[20...]) == 0xf54f_2dcb)
    #expect(DiscoveryChecksum.checksum(of: Captures.heartbeat[20...]) == 0xdaca_1cd3)
  }

  @Test func differsFromTheZlibVariant() {
    // zlib's CRC-32 of this input is 0xcbf43926.
    #expect(DiscoveryChecksum.checksum(of: Array("123456789".utf8)) == 0x2dfd_2d88)
  }
}
