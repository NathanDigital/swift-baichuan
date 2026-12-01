@testable import Baichuan

/// A stand-in for a camera at the BC message level, answering as the test camera was seen to.
struct FakeCamera: Sendable {
  struct UnexpectedMessage: Error {}

  var username = "admin"
  var password = "example-password"
  var nonce = "5f3c9a-example-nonce"
  var negotiationReply: UInt16 = 0xdd12
  var remainingAttempts = 9
  var image: [UInt8] = (0..<25_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
  var chunkByteCount = 10_000
  /// The size the camera announces, when it differs from the image it sends.
  var announcedByteCount: Int?
  /// The response code for a snapshot request, when it is not a success.
  var snapshotFailureCode: UInt16?
  /// Whether the image data is sent ahead of the reply that announces it.
  var sendsImageBeforeReply = false

  /// The cipher a client arrives at when it logs in with the right password.
  var cipher: BCCipher {
    BCCipher(negotiationReply: negotiationReply, nonce: nonce, password: password) ?? .none
  }

  private func reply(
    to request: BCMessage, code: UInt16 = 200, extensionXML: String = "", xml: String = "",
    binary: [UInt8] = [], using cipher: BCCipher
  ) throws -> BCMessage {
    BCMessage(
      id: request.id, number: request.number, responseCode: code, messageClass: 0,
      extensionBytes: try cipher.encrypt(Array(extensionXML.utf8)),
      payload: binary.isEmpty ? try cipher.encrypt(Array(xml.utf8)) : binary
    )
  }

  /// Returns what the camera sends in answer to `message`.
  func replies(to message: BCMessage) throws -> [BCMessage] {
    let declaration = #"<?xml version="1.0" encoding="UTF-8" ?>"#
    switch (message.id, message.messageClass) {
    case (CameraSession.loginMessageID, BCMessage.legacyClass):
      let xml = """
        \(declaration)
        <body>
        <Encryption version="1.1">
        <type>md5</type>
        <nonce>\(nonce)</nonce>
        </Encryption>
        </body>

        """
      return [
        BCMessage(
          id: message.id, number: message.number, responseCode: negotiationReply,
          messageClass: BCMessage.negotiationReplyClass,
          payload: BCCipher.xor(Array(xml.utf8), offset: 0))
      ]

    case (CameraSession.loginMessageID, _):
      let text = String(decoding: BCCipher.xor(message.payload, offset: 0), as: UTF8.self)
      guard let user = XMLNode(parsing: text)?.child(named: "LoginUser") else {
        throw UnexpectedMessage()
      }
      let expectedUser = String(BCCipher.md5Hex(of: username + nonce).prefix(31))
      let expectedPassword = String(BCCipher.md5Hex(of: password + nonce).prefix(31))
      guard
        user.child(named: "userName")?.text == expectedUser,
        user.child(named: "password")?.text == expectedPassword
      else {
        let xml = """
          \(declaration)
          <body>
          <LoginErrInfo version="1.1">
          <remainTimes>\(remainingAttempts)</remainTimes>
          </LoginErrInfo>
          </body>

          """
        return [try reply(to: message, code: 401, xml: xml, using: .xor)]
      }
      let deviceInfo =
        "\(declaration)\n<body>\n<DeviceInfo version=\"1.1\">\n<type>wifi_solo_ipc</type>\n</DeviceInfo>\n</body>\n"
      let battery = "\(declaration)\n<body>\n<BatteryList version=\"1.1\" />\n</body>\n"
      return [
        try reply(to: message, xml: deviceInfo, using: .xor),
        BCMessage(
          id: CameraSession.keepAliveMessageID, number: 0, responseCode: 200, messageClass: 0),
        BCMessage(
          id: 252, number: 0, responseCode: 200, messageClass: 0,
          payload: try cipher.encrypt(Array(battery.utf8))),
      ]

    case (CameraSession.snapshotMessageID, _):
      let text = String(decoding: try cipher.decrypt(message.payload), as: UTF8.self)
      guard XMLNode(parsing: text)?.child(named: "Snap") != nil else { throw UnexpectedMessage() }
      if let snapshotFailureCode {
        return [try reply(to: message, code: snapshotFailureCode, using: cipher)]
      }
      let snap = """
        \(declaration)
        <body>
        <Snap version="1.1">
        <channelId>0</channelId>
        <fileName>01_20261202095801000.jpg</fileName>
        <time>0</time>
        <pictureSize>\(announcedByteCount ?? image.count)</pictureSize>
        </Snap>
        </body>

        """
      let announcement = try reply(to: message, xml: snap, using: cipher)
      var chunks: [BCMessage] = []
      var encryptsBinary = false
      if case .aes(_, encryptsBinary: true) = cipher { encryptsBinary = true }
      func description(encryptedByteCount: Int) -> String {
        """
        \(declaration)
        <Extension version="1.1">
        <binaryData>1</binaryData>
        <encryptLen>\(encryptedByteCount)</encryptLen>
        </Extension>

        """
      }
      for start in stride(from: 0, to: image.count, by: chunkByteCount) {
        let chunk = Array(image[start..<min(start + chunkByteCount, image.count)])
        chunks.append(
          try reply(
            to: message, extensionXML: description(encryptedByteCount: chunk.count),
            binary: encryptsBinary ? try cipher.encrypt(chunk) : chunk, using: cipher))
      }
      chunks.append(
        try reply(
          to: message, code: 201, extensionXML: description(encryptedByteCount: 0), using: cipher))
      return sendsImageBeforeReply
        ? chunks.dropLast() + [announcement] + chunks.suffix(1) : [announcement] + chunks

    default:
      return []
    }
  }
}
