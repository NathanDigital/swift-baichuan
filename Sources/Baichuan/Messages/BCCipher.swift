import Crypto
import CryptoExtras
import Foundation

/// The encryption a camera chose during login.
enum BCCipher: Equatable, Sendable {
  /// Nothing is encrypted.
  case none

  /// XML is XORed with a fixed key.
  case xor

  /// XML is encrypted with AES; binary payloads too when `encryptsBinary` is set.
  case aes(key: [UInt8], encryptsBinary: Bool)

  /// What the client asks for in the first login message: AES at most.
  static let request: UInt16 = 0xdc12

  private static let xorKey: [UInt8] = [0x1f, 0x2d, 0x3c, 0x4b, 0x5a, 0x69, 0x78, 0xff]
  private static let aesIV = Array("0123456789abcdef".utf8)

  /// Creates the cipher for the camera's choice, or returns `nil` when the choice is unknown.
  init?(negotiationReply: UInt16, nonce: String, password: String) {
    switch negotiationReply {
    case 0xdd00: self = .none
    case 0xdd01: self = .xor
    case 0xdd02:
      self = .aes(key: Self.aesKey(nonce: nonce, password: password), encryptsBinary: false)
    case 0xdd12:
      self = .aes(key: Self.aesKey(nonce: nonce, password: password), encryptsBinary: true)
    default: return nil
    }
  }

  /// Encrypts `bytes`; `offset` is the message's channel id, which the XOR scheme mixes in.
  func encrypt(_ bytes: [UInt8], offset: UInt8 = 0) throws -> [UInt8] {
    switch self {
    case .none: return bytes
    case .xor: return Self.xor(bytes, offset: offset)
    case .aes(let key, _):
      let iv = try AES._CFB.IV(ivBytes: Self.aesIV)
      return Array(try AES._CFB.encrypt(bytes, using: SymmetricKey(data: key), iv: iv))
    }
  }

  /// Decrypts `bytes`; `offset` is the message's channel id, which the XOR scheme mixes in.
  func decrypt(_ bytes: [UInt8], offset: UInt8 = 0) throws -> [UInt8] {
    switch self {
    case .none: return bytes
    case .xor: return Self.xor(bytes, offset: offset)
    case .aes(let key, _):
      let iv = try AES._CFB.IV(ivBytes: Self.aesIV)
      return Array(try AES._CFB.decrypt(bytes, using: SymmetricKey(data: key), iv: iv))
    }
  }

  /// Applies the XOR scheme, which is its own inverse.
  static func xor(_ bytes: [UInt8], offset: UInt8) -> [UInt8] {
    bytes.enumerated().map { index, byte in
      byte ^ xorKey[(Int(offset) + index) % xorKey.count] ^ offset
    }
  }

  /// Returns the AES key for a login: the first 16 characters of the MD5 of `nonce-password`.
  static func aesKey(nonce: String, password: String) -> [UInt8] {
    Array(md5Hex(of: "\(nonce)-\(password)").utf8.prefix(16))
  }

  /// Returns the MD5 of `text` as 32 upper-case hexadecimal digits.
  static func md5Hex(of text: String) -> String {
    let digits = Array("0123456789ABCDEF".utf8)
    var hex: [UInt8] = []
    for byte in Insecure.MD5.hash(data: Array(text.utf8)) {
      hex.append(digits[Int(byte >> 4)])
      hex.append(digits[Int(byte & 0x0f)])
    }
    return String(decoding: hex, as: UTF8.self)
  }
}
