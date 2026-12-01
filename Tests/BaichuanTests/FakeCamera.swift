import Synchronization

@testable import Baichuan

/// The settings a fake camera keeps between requests.
final class FakeCameraLights: Sendable {
  /// Whether the floodlight is on.
  let floodlightIsOn = Mutex(false)

  /// The `LedState` element the camera reports, as the test camera sent it.
  let ledState = Mutex(
    XMLNode(
      name: "LedState",
      children: [
        XMLNode(name: "channelId", text: "0"),
        XMLNode(name: "ledVersion", text: "2"),
        XMLNode(name: "IRLedBrightness", text: "100"),
        XMLNode(name: "state", text: "auto"),
        XMLNode(name: "lightState", text: "open"),
      ]))
}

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
  /// The body of the reply to a successful login: the test camera's, less the fields that
  /// identify it.
  var loginReplyXML = """
    <?xml version="1.0" encoding="UTF-8" ?>
    <body>
    <DeviceInfo version="1.1">
    <IOInputPortNum>0</IOInputPortNum>
    <IOOutputPortNum>0</IOOutputPortNum>
    <diskNum>0</diskNum>
    <type>wifi_solo_ipc</type>
    <channelNum>1</channelNum>
    <audioNum>1</audioNum>
    <ipChannel>0</ipChannel>
    <analogChnNum>1</analogChnNum>
    <resolution>
    <resolutionName>3840*2160</resolutionName>
    <width>3840</width>
    <height>2160</height>
    </resolution>
    <language>English</language>
    <sdCard>1</sdCard>
    <ptzMode>none</ptzMode>
    <typeInfo>IPC</typeInfo>
    <norm>NTSC</norm>
    <osdFormat>MDY</osdFormat>
    <userVer>1</userVer>
    <authMode>0</authMode>
    </DeviceInfo>
    <StreamInfoList version="1.1">
    <StreamInfo>
    <channelBits>1</channelBits>
    <encodeTable>
    <type>mainStream</type>
    <resolution>
    <width>3840</width>
    <height>2160</height>
    </resolution>
    <videoEncType>1</videoEncType>
    <defaultFramerate>15</defaultFramerate>
    <defaultBitrate>2048</defaultBitrate>
    <framerateTable>15,12,10</framerateTable>
    <bitrateTable>1024,1536,2048,3072,4096</bitrateTable>
    </encodeTable>
    <encodeTable>
    <type>subStream</type>
    <resolution>
    <width>896</width>
    <height>512</height>
    </resolution>
    <videoEncType>0</videoEncType>
    <defaultFramerate>15</defaultFramerate>
    <defaultBitrate>672</defaultBitrate>
    <framerateTable>15,10</framerateTable>
    <bitrateTable>64,128,160,192,256,384,512,672</bitrateTable>
    </encodeTable>
    </StreamInfo>
    </StreamInfoList>
    </body>

    """
  /// The body of the reply to a battery request, as the test camera sent it.
  var batteryXML = """
    <?xml version="1.0" encoding="UTF-8" ?>
    <body>
    <BatteryInfo version="1.1">
    <channelId>0</channelId>
    <chargeStatus>chargeComplete</chargeStatus>
    <adapterStatus>adapter</adapterStatus>
    <voltage>4181</voltage>
    <current>0</current>
    <temperature>24</temperature>
    <batteryPercent>100</batteryPercent>
    <lowPower>0</lowPower>
    <batteryVersion>2</batteryVersion>
    </BatteryInfo>
    </body>

    """
  /// The response code for a battery request, when it is not a success.
  var batteryFailureCode: UInt16?
  /// The light settings, shared by every copy of this camera.
  let lights = FakeCameraLights()
  /// Whether the camera has a floodlight to report on.
  var hasFloodlight = true
  /// The response code for a request about the infrared and status lights, when it is not a success.
  var ledFailureCode: UInt16?
  /// The media packets a live stream carries before it falls silent.
  var mediaPackets = MediaFixtures.stream
  /// The response code for a request to start a live stream, when it is not a success.
  var videoFailureCode: UInt16?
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

  private func videoMessage(
    for request: BCMessage, code: UInt16 = 200, extensionXML: String, payload: [UInt8]
  ) throws -> BCMessage {
    BCMessage(
      id: request.id, streamType: request.streamType, number: request.number, responseCode: code,
      messageClass: 0, extensionBytes: try cipher.encrypt(Array(extensionXML.utf8)),
      payload: payload)
  }

  /// The floodlight status the camera sends unasked: an empty list, or one naming the light.
  private func floodlightStatus(named: Bool) throws -> BCMessage {
    let declaration = #"<?xml version="1.0" encoding="UTF-8" ?>"#
    let isOn = lights.floodlightIsOn.withLock { $0 }
    let xml =
      named
      ? """
      \(declaration)
      <body>
      <FloodlightStatusList version="1.1">
      <FloodlightStatus>
      <channel>0</channel>
      <status>\(isOn ? 1 : 0)</status>
      </FloodlightStatus>
      </FloodlightStatusList>
      </body>

      """
      : "\(declaration)\n<body>\n<FloodlightStatusList version=\"1.1\" />\n</body>\n"
    return BCMessage(
      id: CameraSession.floodlightStatusMessageID, number: 0, responseCode: 200, messageClass: 0,
      payload: try cipher.encrypt(Array(xml.utf8)))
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
      let battery = "\(declaration)\n<body>\n<BatteryList version=\"1.1\" />\n</body>\n"
      return [
        try reply(to: message, xml: loginReplyXML, using: .xor),
        BCMessage(
          id: CameraSession.keepAliveMessageID, number: 0, responseCode: 200, messageClass: 0),
        BCMessage(
          id: 252, number: 0, responseCode: 200, messageClass: 0,
          payload: try cipher.encrypt(Array(battery.utf8))),
        try floodlightStatus(named: false),
      ] + (hasFloodlight ? [try floodlightStatus(named: true)] : [])

    case (CameraSession.ledStateMessageID, _):
      if let ledFailureCode { return [try reply(to: message, code: ledFailureCode, using: cipher)] }
      let state = lights.ledState.withLock { $0 }
      let body = state.children.map(\.serialized).joined()
      let xml = "\(declaration)\n<body>\n<LedState version=\"1.1\">\n\(body)</LedState>\n</body>\n"
      return [try reply(to: message, xml: xml, using: cipher)]

    case (CameraSession.setLEDStateMessageID, _):
      let text = String(decoding: try cipher.decrypt(message.payload), as: UTF8.self)
      guard text.hasPrefix(declaration), text.contains(#"<LedState version="1.1">"#),
        let state = XMLNode(parsing: text)?.child(named: "LedState")
      else { throw UnexpectedMessage() }
      lights.ledState.withLock { $0 = state }
      return [try reply(to: message, using: cipher)]

    case (CameraSession.floodlightMessageID, _):
      let text = String(decoding: try cipher.decrypt(message.payload), as: UTF8.self)
      guard
        let manual = XMLNode(parsing: text)?.child(named: "FloodlightManual"),
        let status = manual.child(named: "status")?.text, manual.child(named: "duration") != nil
      else { throw UnexpectedMessage() }
      let changed = lights.floodlightIsOn.withLock { isOn in
        defer { isOn = status == "1" }
        return isOn != (status == "1")
      }
      // As the test camera does: a status follows only when the light changed.
      return [try reply(to: message, using: cipher)]
        + (changed ? [try floodlightStatus(named: true)] : [])

    case (CameraSession.startVideoMessageID, _):
      let text = String(decoding: try cipher.decrypt(message.payload), as: UTF8.self)
      guard XMLNode(parsing: text)?.child(named: "Preview") != nil else {
        throw UnexpectedMessage()
      }
      if let videoFailureCode {
        return [
          try videoMessage(for: message, code: videoFailureCode, extensionXML: "", payload: [])
        ]
      }
      // As the test camera does: the first packet in the clear, then for each packet its first
      // 1024 bytes encrypted and the rest, if any, in a second message in the clear.
      var messages: [BCMessage] = []
      for (index, packet) in mediaPackets.enumerated() {
        guard index > 0 else {
          let description =
            "\(declaration)\n<Extension version=\"1.1\">\n<binaryData>1</binaryData>\n</Extension>\n"
          messages.append(
            try videoMessage(for: message, extensionXML: description, payload: packet))
          continue
        }
        let head = Array(packet.prefix(1024))
        let description = """
          \(declaration)
          <Extension version="1.1">
          <encryptLen>\(head.count)</encryptLen>
          <binaryData>1</binaryData>
          <checkPos>0</checkPos>
          <checkValue>\(head.littleEndianUInt32(at: 0) ?? 0)</checkValue>
          </Extension>

          """
        messages.append(
          try videoMessage(
            for: message, extensionXML: description, payload: try cipher.encrypt(head)))
        let rest = Array(packet.dropFirst(1024))
        if !rest.isEmpty {
          let description = """
            \(declaration)
            <Extension version="1.1">
            <checkPos>0</checkPos>
            <checkValue>\(rest.littleEndianUInt32(at: 0) ?? 0)</checkValue>
            </Extension>

            """
          messages.append(try videoMessage(for: message, extensionXML: description, payload: rest))
        }
      }
      return messages

    case (CameraSession.stopVideoMessageID, _):
      return [try videoMessage(for: message, extensionXML: "", payload: [])]

    case (CameraSession.batteryMessageID, _):
      let text = String(decoding: try cipher.decrypt(message.extensionBytes), as: UTF8.self)
      guard XMLNode(parsing: text)?.name == "Extension" else { throw UnexpectedMessage() }
      if let batteryFailureCode {
        return [try reply(to: message, code: batteryFailureCode, using: cipher)]
      }
      return [try reply(to: message, xml: batteryXML, using: cipher)]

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
