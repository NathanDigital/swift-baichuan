import Testing

@testable import Baichuan

/// The expected values were produced by the probe script whose login and image the camera accepted,
/// from made-up credentials.
@Suite struct BCCipherTests {
  static let nonce = "5f3c9a-example-nonce"
  static let password = "example-password"
  static let key = Array("70D5996F158CCC67".utf8)

  @Test func md5HexMatchesTheRFC1321TestSuite() {
    #expect(BCCipher.md5Hex(of: "") == "D41D8CD98F00B204E9800998ECF8427E")
    #expect(BCCipher.md5Hex(of: "abc") == "900150983CD24FB0D6963F7D28E17F72")
  }

  @Test func derivesTheAESKeyFromNonceAndPassword() {
    #expect(BCCipher.aesKey(nonce: Self.nonce, password: Self.password) == Self.key)
  }

  @Test func xorMatchesTheStartOfEveryXMLMessage() {
    let plain = Array(#"<?xml version="1.0" encoding="UTF-8" ?>"#.utf8)
    let expected = Captures.bytes(
      fromHex: "2312442636490e9a6d5e552434545ace311d1e6b3f071b907b44522c674b2dab590004697a5646")
    #expect(BCCipher.xor(plain, offset: 0) == expected)
    #expect(BCCipher.xor(expected, offset: 0) == plain)
  }

  @Test func xorMixesInTheOffset() {
    #expect(
      BCCipher.xor(Array("<body>".utf8), offset: 3) == Captures.bytes(fromHex: "743b051f8522"))
  }

  @Test func aesMatchesAnotherImplementationAcrossBlocks() throws {
    let cipher = BCCipher.aes(key: Self.key, encryptsBinary: true)
    let plain = Array("<binaryData>1</binaryData> and more than one block".utf8)
    let expected = Captures.bytes(
      fromHex: """
        800ab549fbd566423d348f92a8f7ddc2e5146f9572964026044c8c65a6ea62550dfd673855dac2f307c5037b92dc4d\
        da8eec
        """)
    #expect(try cipher.encrypt(plain) == expected)
    #expect(try cipher.decrypt(expected) == plain)
  }

  @Test func aesStartsAfreshForEveryCall() throws {
    let cipher = BCCipher.aes(key: Self.key, encryptsBinary: true)
    let plain = Array("the same bytes".utf8)
    #expect(try cipher.encrypt(plain) == cipher.encrypt(plain))
    #expect(try cipher.encrypt([]) == [])
  }

  @Test(arguments: [BCCipher.none, .xor, .aes(key: key, encryptsBinary: false)])
  func decryptUndoesEncrypt(cipher: BCCipher) throws {
    let plain = Array(UInt8.min...UInt8.max)
    #expect(try cipher.decrypt(cipher.encrypt(plain, offset: 5), offset: 5) == plain)
  }

  @Test func choosesTheCipherFromTheCamerasReply() {
    func cipher(_ reply: UInt16) -> BCCipher? {
      BCCipher(negotiationReply: reply, nonce: Self.nonce, password: Self.password)
    }
    #expect(cipher(0xdd00) == BCCipher.none)
    #expect(cipher(0xdd01) == .xor)
    #expect(cipher(0xdd02) == .aes(key: Self.key, encryptsBinary: false))
    #expect(cipher(0xdd12) == .aes(key: Self.key, encryptsBinary: true))
    #expect(cipher(0xdd03) == nil)
    #expect(cipher(200) == nil)
  }
}
