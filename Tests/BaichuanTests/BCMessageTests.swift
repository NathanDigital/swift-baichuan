import Testing

@testable import Baichuan

@Suite struct BCMessageTests {
  /// Headers the camera sent in a probe run; headers are not encrypted and hold nothing secret.
  static let negotiationReplyHeader = Captures.bytes(
    fromHex: "f0debc0a010000009e0000000000000012dd1466")
  static let imageChunkHeader = Captures.bytes(
    fromHex: "f0debc0a6d0000009927000000000100c800000089000000")
  static let imageEndHeader = Captures.bytes(
    fromHex: "f0debc0a6d0000008500000000000100c900000085000000")
  /// The header-only keep-alive the camera pushed after login.
  static let keepAlive = Captures.bytes(fromHex: "f0debc0aea0000000000000000000000c800000000000000")

  @Test func parsesTheCapturedNegotiationReplyHeader() throws {
    var parser = BCMessageParser()
    let body = [UInt8](repeating: 0x55, count: 158)
    let message = try #require(parser.append(Self.negotiationReplyHeader + body).first)
    #expect(message.id == 1)
    #expect(message.number == 0)
    #expect(message.responseCode == 0xdd12)
    #expect(message.messageClass == BCMessage.negotiationReplyClass)
    #expect(message.extensionBytes.isEmpty)
    #expect(message.payload == body)
    #expect(message.encoded() == Self.negotiationReplyHeader + body)
  }

  @Test func parsesTheCapturedImageChunkHeader() throws {
    var parser = BCMessageParser()
    let body = (0..<10137).map { UInt8(truncatingIfNeeded: $0) }
    let message = try #require(parser.append(Self.imageChunkHeader + body).first)
    #expect(message.id == 109)
    #expect(message.number == 1)
    #expect(message.responseCode == 200)
    #expect(message.messageClass == 0)
    #expect(message.extensionBytes == Array(body[..<137]))
    #expect(message.payload == Array(body[137...]))
    #expect(message.encoded() == Self.imageChunkHeader + body)
  }

  @Test func parsesTheCapturedImageEndAndKeepAlive() {
    var parser = BCMessageParser()
    let end = Self.imageEndHeader + [UInt8](repeating: 1, count: 133)
    let messages = parser.append(end + Self.keepAlive)
    #expect(messages.map(\.id) == [109, 234])
    #expect(messages.map(\.responseCode) == [201, 200])
    #expect(messages[0].extensionBytes.count == 133)
    #expect(messages[0].payload.isEmpty)
    #expect(messages[1].payload.isEmpty)
  }

  @Test func encodesTheFirstLoginMessage() {
    let message = BCMessage(
      id: 1, number: 0, responseCode: BCCipher.request, messageClass: BCMessage.legacyClass)
    #expect(
      message.encoded() == Captures.bytes(fromHex: "f0debc0a01000000000000000000000012dc1465"))
  }

  @Test func encodesARequestWithExtensionAndPayload() {
    let message = BCMessage(
      id: 109, channelID: 2, streamType: 1, number: 0x0304, extensionBytes: [0xe1, 0xe2],
      payload: [0xa1])
    let expected = "f0debc0a6d000000030000000201040300001464" + "02000000" + "e1e2a1"
    #expect(message.encoded() == Captures.bytes(fromHex: expected))
    var parser = BCMessageParser()
    #expect(parser.append(message.encoded()) == [message])
  }

  @Test func assemblesMessagesFromAnySlicing() {
    let first = BCMessage(id: 1, number: 0, extensionBytes: [1, 2, 3], payload: [4, 5])
    let second = BCMessage(id: 234, number: 7, responseCode: 200)
    let third = BCMessage(
      id: 1, number: 0, responseCode: 0xdd12, messageClass: BCMessage.negotiationReplyClass,
      payload: [9])
    let stream = first.encoded() + second.encoded() + third.encoded()
    for sliceLength in 1...stream.count {
      var parser = BCMessageParser()
      var messages: [BCMessage] = []
      for start in stride(from: 0, to: stream.count, by: sliceLength) {
        messages += parser.append(Array(stream[start..<min(start + sliceLength, stream.count)]))
      }
      #expect(messages == [first, second, third])
    }
  }

  @Test func skipsBytesThatAreNotAMessage() {
    let message = BCMessage(id: 3, number: 1, payload: [7])
    var parser = BCMessageParser()
    #expect(parser.append([0xf0, 0xde, 0x00, 0x11, 0x22]).isEmpty)
    #expect(parser.append([0x33, 0xf0, 0xde] + [0xbc]).isEmpty)
    #expect(
      parser.append([0x00] + message.encoded() + [0xff, 0xf0] + message.encoded()) == [
        message, message,
      ])
  }

  @Test func treatsAnOversizedBodyAsCorruption() {
    var oversized = BCMessage(id: 3, number: 1).encoded()
    oversized.replaceSubrange(8..<12, with: [0x01, 0x00, 0x10, 0x00])
    let message = BCMessage(id: 4, number: 2, payload: [1])
    var parser = BCMessageParser()
    #expect(parser.append(oversized + message.encoded()) == [message])
  }

  @Test func clampsAPayloadOffsetBeyondTheBody() throws {
    var bytes = BCMessage(id: 3, number: 1, payload: [1, 2, 3]).encoded()
    bytes.replaceSubrange(20..<24, with: [0xff, 0xff, 0xff, 0xff])
    var parser = BCMessageParser()
    let message = try #require(parser.append(bytes).first)
    #expect(message.extensionBytes == [1, 2, 3])
    #expect(message.payload.isEmpty)
  }

  @Test func survivesArbitraryBytesAndStillFindsTheNextMessage() {
    let message = BCMessage(id: 3, number: 1, payload: [7])
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<300 {
      var parser = BCMessageParser()
      var noise = (0..<Int.random(in: 0...200, using: &generator)).map { _ in
        UInt8.random(in: .min ... .max, using: &generator)
      }
      if Bool.random(using: &generator), noise.count >= 12 {
        noise.replaceSubrange(0..<4, with: BCMessage.magic)
        noise.replaceSubrange(8..<12, with: [0x10, 0x00, 0x00, 0x00])
      }
      _ = parser.append(noise)
      // Whatever came before, a run of intact messages longer than any pending body gets through.
      let found = parser.append(Array(repeating: message.encoded(), count: 12).flatMap { $0 })
      #expect(found.contains(message))
    }
  }
}
