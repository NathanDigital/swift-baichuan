/// One BC message: a header, an optional extension and an optional payload.
///
/// The extension and payload are held as they travel, which is encrypted for most messages.
struct BCMessage: Equatable, Sendable {
  /// The four bytes every message starts with.
  static let magic: [UInt8] = [0xf0, 0xde, 0xbc, 0x0a]

  /// The class of the first login message, which has a 20-byte header.
  static let legacyClass: UInt16 = 0x6514

  /// The class of the camera's reply to the first login message, which has a 20-byte header.
  static let negotiationReplyClass: UInt16 = 0x6614

  /// The class of every other request, which has a 24-byte header.
  static let modernClass: UInt16 = 0x6414

  /// Which operation this is.
  var id: UInt32

  /// The channel the message is about; zero for a standalone camera.
  var channelID: UInt8 = 0

  /// The stream the message is about: zero for main, one for sub.
  var streamType: UInt8 = 0

  /// The number the requester chose, which replies echo.
  var number: UInt16

  /// The response code, or the encryption request or choice during login.
  var responseCode: UInt16 = 0

  /// The message class, which decides the header length.
  var messageClass: UInt16 = BCMessage.modernClass

  /// The extension, as it travels.
  var extensionBytes: [UInt8] = []

  /// The payload, as it travels.
  var payload: [UInt8] = []

  /// Returns the header length that messages of `messageClass` have.
  static func headerLength(forClass messageClass: UInt16) -> Int {
    messageClass == legacyClass || messageClass == negotiationReplyClass ? 20 : 24
  }

  /// Returns the bytes of the message as it travels.
  func encoded() -> [UInt8] {
    let hasOffset = Self.headerLength(forClass: messageClass) == 24
    let body = hasOffset ? extensionBytes + payload : payload
    var bytes = Self.magic
    bytes.reserveCapacity(24 + body.count)
    bytes.appendLittleEndian(id)
    bytes.appendLittleEndian(UInt32(truncatingIfNeeded: body.count))
    bytes.append(channelID)
    bytes.append(streamType)
    bytes.appendLittleEndian(number)
    bytes.appendLittleEndian(responseCode)
    bytes.appendLittleEndian(messageClass)
    if hasOffset {
      bytes.appendLittleEndian(UInt32(truncatingIfNeeded: extensionBytes.count))
    }
    bytes.append(contentsOf: body)
    return bytes
  }
}

/// Cuts a byte stream into BC messages, however the stream is sliced.
struct BCMessageParser: Sendable {
  /// The longest body accepted; a header announcing more is treated as corruption.
  static let maximumBodyLength = 1 << 20

  private var buffer: [UInt8] = []

  /// Creates a parser at the start of a stream.
  init() {}

  /// Takes in the next bytes of the stream and returns the messages they complete.
  ///
  /// Bytes that are not part of a message are skipped up to the next magic.
  mutating func append(_ bytes: [UInt8]) -> [BCMessage] {
    buffer.append(contentsOf: bytes)
    var messages: [BCMessage] = []
    var position = 0
    while true {
      guard let start = firstMagic(from: position) else {
        // Keep only a tail that could be the start of a magic.
        position = max(position, buffer.count - (BCMessage.magic.count - 1))
        break
      }
      position = start
      guard
        let id = buffer.littleEndianUInt32(at: position + 4),
        let bodyLength = buffer.littleEndianUInt32(at: position + 8),
        let number = buffer.littleEndianUInt16(at: position + 14),
        let responseCode = buffer.littleEndianUInt16(at: position + 16),
        let messageClass = buffer.littleEndianUInt16(at: position + 18)
      else { break }
      guard bodyLength <= UInt32(Self.maximumBodyLength) else {
        position += 1
        continue
      }
      let headerLength = BCMessage.headerLength(forClass: messageClass)
      let bodyStart = position + headerLength
      let bodyEnd = bodyStart + Int(bodyLength)
      guard buffer.count >= bodyEnd else { break }
      var offset = 0
      if headerLength == 24, let payloadOffset = buffer.littleEndianUInt32(at: position + 20) {
        offset = Int(min(payloadOffset, bodyLength))
      }
      messages.append(
        BCMessage(
          id: id,
          channelID: buffer[position + 12],
          streamType: buffer[position + 13],
          number: number,
          responseCode: responseCode,
          messageClass: messageClass,
          extensionBytes: Array(buffer[bodyStart..<(bodyStart + offset)]),
          payload: Array(buffer[(bodyStart + offset)..<bodyEnd])
        )
      )
      position = bodyEnd
    }
    buffer.removeFirst(position)
    return messages
  }

  private func firstMagic(from start: Int) -> Int? {
    let magic = BCMessage.magic
    guard buffer.count - start >= magic.count else { return nil }
    return (start...(buffer.count - magic.count)).first { index in
      buffer[index] == magic[0] && buffer[index + 1] == magic[1]
        && buffer[index + 2] == magic[2] && buffer[index + 3] == magic[3]
    }
  }
}
