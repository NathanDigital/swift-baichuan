import Synchronization

/// The BC conversation with a camera: logging in and asking for things.
///
/// It reads messages from a stream and sends them through a closure, so it runs without a network.
struct CameraSession: Sendable {
  /// What the camera has sent unasked that a later question needs.
  private final class Pushes: Sendable {
    /// The most recent floodlight status messages, oldest first, as they travelled.
    let floodlight = Mutex<[BCMessage]>([])
  }

  /// How many floodlight status messages are kept.
  private static let keptFloodlightMessages = 4

  private let pushes = Pushes()

  /// Creates a session over a stream of arriving messages and a way to send one.
  init(
    messages: AsyncThrowingStream<BCMessage, any Error>,
    send: @escaping @Sendable (BCMessage) async throws -> Void
  ) {
    self.messages = messages
    self.send = send
  }

  /// The id of the login message.
  static let loginMessageID: UInt32 = 1

  /// The id of the message that starts a live stream and carries it.
  static let startVideoMessageID: UInt32 = 3

  /// The id of the message that stops a live stream.
  static let stopVideoMessageID: UInt32 = 4

  /// The id of the snapshot message.
  static let snapshotMessageID: UInt32 = 109

  /// The id of the request for the state of the infrared and status lights.
  static let ledStateMessageID: UInt32 = 208

  /// The id of the message that sets the infrared and status lights.
  static let setLEDStateMessageID: UInt32 = 209

  /// The id of the message that switches the floodlight.
  static let floodlightMessageID: UInt32 = 288

  /// The id of the floodlight status the camera sends unasked.
  static let floodlightStatusMessageID: UInt32 = 291

  /// The id of the battery request.
  static let batteryMessageID: UInt32 = 253

  /// The id of the keep-alive message the camera sends on UDP connections.
  static let keepAliveMessageID: UInt32 = 234

  /// The largest image accepted, in bytes.
  static let maximumImageByteCount = 64 << 20

  /// The messages arriving from the camera.
  let messages: AsyncThrowingStream<BCMessage, any Error>

  /// Sends one message to the camera.
  let send: @Sendable (BCMessage) async throws -> Void

  /// What a successful login establishes.
  struct Login: Equatable, Sendable {
    /// The cipher the camera chose for the rest of the session.
    var cipher: BCCipher

    /// What the camera said about itself.
    var deviceInfo: DeviceInfo
  }

  /// Logs in.
  ///
  /// - Throws: ``CameraError/loginRejected(remainingAttempts:)`` when the camera rejects the
  ///   credentials.
  func logIn(username: String, password: String) async throws -> Login {
    let number: UInt16 = 0
    try await send(
      BCMessage(
        id: Self.loginMessageID,
        number: number,
        responseCode: BCCipher.request,
        messageClass: BCMessage.legacyClass
      )
    )
    let negotiation = try await nextMessage(withID: Self.loginMessageID)
    let encryption = try Self.xml(BCCipher.xor(negotiation.payload, offset: negotiation.channelID))
    guard let nonce = encryption.child(named: "Encryption")?.child(named: "nonce")?.text,
      !nonce.isEmpty
    else { throw CameraError.malformedResponse }
    guard
      let cipher = BCCipher(
        negotiationReply: negotiation.responseCode, nonce: nonce, password: password)
    else { throw CameraError.unsupportedEncryption(code: negotiation.responseCode) }

    let credentials = """
      <?xml version="1.0" encoding="UTF-8" ?>
      <body>
      <LoginUser version="1.1">
      <userName>\(String(BCCipher.md5Hex(of: username + nonce).prefix(31)))</userName>
      <password>\(String(BCCipher.md5Hex(of: password + nonce).prefix(31)))</password>
      <userVer>1</userVer>
      </LoginUser>
      <LoginNet version="1.1">
      <type>LAN</type>
      <udpPort>0</udpPort>
      </LoginNet>
      </body>

      """
    try await send(
      BCMessage(
        id: Self.loginMessageID,
        number: number,
        payload: BCCipher.xor(Array(credentials.utf8), offset: 0)
      )
    )
    let reply = try await nextMessage(withID: Self.loginMessageID)
    switch reply.responseCode {
    case 200:
      let body = try Self.xml(BCCipher.xor(reply.payload, offset: reply.channelID))
      guard let deviceInfo = DeviceInfo(loginReply: body) else {
        throw CameraError.malformedResponse
      }
      return Login(cipher: cipher, deviceInfo: deviceInfo)
    case 401:
      let info = try? Self.xml(BCCipher.xor(reply.payload, offset: reply.channelID))
      let remaining = info?.child(named: "LoginErrInfo")?.child(named: "remainTimes")?.text
      throw CameraError.loginRejected(remainingAttempts: remaining.flatMap { Int($0) })
    default:
      throw CameraError.requestFailed(
        messageID: Self.loginMessageID, responseCode: reply.responseCode)
    }
  }

  /// Asks the camera for the state of its battery.
  func batteryStatus(cipher: BCCipher, number: UInt16) async throws -> BatteryStatus {
    try await send(
      BCMessage(
        id: Self.batteryMessageID,
        number: number,
        extensionBytes: try cipher.encrypt(Array(Self.channelExtensionXML.utf8))
      )
    )
    let reply = try await nextMessage(withID: Self.batteryMessageID)
    guard reply.responseCode == 200 else {
      throw CameraError.requestFailed(messageID: reply.id, responseCode: reply.responseCode)
    }
    let body = try Self.xml(cipher.decrypt(reply.payload, offset: reply.channelID))
    guard let status = body.child(named: "BatteryInfo").flatMap({ BatteryStatus($0) }) else {
      throw CameraError.malformedResponse
    }
    return status
  }

  /// Asks the camera for the state of its infrared and status lights.
  func ledState(cipher: BCCipher, number: UInt16) async throws -> LEDState {
    guard let state = LEDState(try await ledStateElement(cipher: cipher, number: number)) else {
      throw CameraError.malformedResponse
    }
    return state
  }

  /// Sets when the infrared lights are on, leaving the camera's other light settings as they are.
  ///
  /// It reads the current settings under `number` and writes them back under `number + 1`.
  func setInfraredMode(_ mode: LEDState.InfraredMode, cipher: BCCipher, number: UInt16) async throws
  {
    var state = try await ledStateElement(cipher: cipher, number: number)
    guard let index = state.children.firstIndex(where: { $0.name == "state" }) else {
      throw CameraError.malformedResponse
    }
    state.children[index].text = mode.rawValue
    let body = state.children.map(\.serialized).joined()
    let request =
      "\(Self.declaration)\n<body>\n<LedState version=\"1.1\">\n\(body)</LedState>\n</body>\n"
    try await send(
      BCMessage(
        id: Self.setLEDStateMessageID,
        number: number &+ 1,
        extensionBytes: try cipher.encrypt(Array(Self.channelExtensionXML.utf8)),
        payload: try cipher.encrypt(Array(request.utf8))
      )
    )
    let reply = try await nextMessage(withID: Self.setLEDStateMessageID)
    guard reply.responseCode == 200 else {
      throw CameraError.requestFailed(messageID: reply.id, responseCode: reply.responseCode)
    }
  }

  private func ledStateElement(cipher: BCCipher, number: UInt16) async throws -> XMLNode {
    try await send(
      BCMessage(
        id: Self.ledStateMessageID,
        number: number,
        extensionBytes: try cipher.encrypt(Array(Self.channelExtensionXML.utf8))
      )
    )
    let reply = try await nextMessage(withID: Self.ledStateMessageID)
    guard reply.responseCode == 200 else {
      throw CameraError.requestFailed(messageID: reply.id, responseCode: reply.responseCode)
    }
    let body = try Self.xml(cipher.decrypt(reply.payload, offset: reply.channelID))
    guard let state = body.child(named: "LedState") else { throw CameraError.malformedResponse }
    return state
  }

  /// Returns whether the floodlight is on, from the status the camera sends unasked.
  ///
  /// The camera sends the status after login and whenever the light changes; it answers no
  /// request for it. This waits for the first status when none has arrived yet.
  func isFloodlightOn(cipher: BCCipher) async throws -> Bool {
    while true {
      if let isOn = try latestFloodlightStatus(cipher: cipher) { return isOn }
      _ = try await nextMessage(withID: Self.floodlightStatusMessageID)
    }
  }

  /// Switches the floodlight, returning once the camera reports the light in the new state.
  func setFloodlight(on isOn: Bool, cipher: BCCipher, number: UInt16) async throws {
    let wasOn = try await isFloodlightOn(cipher: cipher)
    let request = """
      \(Self.declaration)
      <body>
      <FloodlightManual version="1.1">
      <channelId>0</channelId>
      <status>\(isOn ? 1 : 0)</status>
      <duration>180</duration>
      </FloodlightManual>
      </body>

      """
    try await send(
      BCMessage(
        id: Self.floodlightMessageID,
        number: number,
        extensionBytes: try cipher.encrypt(Array(Self.channelExtensionXML.utf8)),
        payload: try cipher.encrypt(Array(request.utf8))
      )
    )
    let reply = try await nextMessage(withID: Self.floodlightMessageID)
    guard reply.responseCode == 200 else {
      throw CameraError.requestFailed(messageID: reply.id, responseCode: reply.responseCode)
    }
    // The camera reports a change a second or two later, and reports nothing when nothing changed.
    guard wasOn != isOn else { return }
    while try latestFloodlightStatus(cipher: cipher) != isOn {
      _ = try await nextMessage(withID: Self.floodlightStatusMessageID)
    }
  }

  /// Returns the newest floodlight status that names a light, or `nil` when none has arrived.
  private func latestFloodlightStatus(cipher: BCCipher) throws -> Bool? {
    for message in pushes.floodlight.withLock({ $0 }).reversed() {
      let body = try Self.xml(cipher.decrypt(message.payload, offset: message.channelID))
      let status = body.child(named: "FloodlightStatusList")?.child(named: "FloodlightStatus")
      if let value = status?.child(named: "status")?.text {
        return value == "1"
      }
    }
    return nil
  }

  /// Asks the camera to start sending a live stream under message number `number`.
  ///
  /// The camera's answer is the stream itself; read it with ``nextMediaBytes(cipher:number:)``.
  func startVideo(from stream: VideoStream, cipher: BCCipher, number: UInt16) async throws {
    let request = """
      <?xml version="1.0" encoding="UTF-8" ?>
      <body>
      <Preview version="1.1">
      <channelId>0</channelId>
      <handle>\(Self.handle(for: stream))</handle>
      <streamType>\(stream == .main ? "mainStream" : "subStream")</streamType>
      </Preview>
      </body>

      """
    try await send(
      BCMessage(
        id: Self.startVideoMessageID,
        streamType: stream == .main ? 0 : 1,
        number: number,
        payload: try cipher.encrypt(Array(request.utf8))
      )
    )
  }

  /// Waits for the next message of the live stream numbered `number` and returns the media bytes
  /// it carries, decrypted.
  func nextMediaBytes(cipher: BCCipher, number: UInt16) async throws -> [UInt8] {
    let message = try await nextMessage(withID: Self.startVideoMessageID, number: number)
    guard message.responseCode == 200 else {
      throw CameraError.requestFailed(messageID: message.id, responseCode: message.responseCode)
    }
    var bytes = message.payload
    // The camera encrypts only the start of each media packet and says how much in the extension.
    if case .aes(_, encryptsBinary: true) = cipher, !message.extensionBytes.isEmpty {
      let description = try Self.xml(
        cipher.decrypt(message.extensionBytes, offset: message.channelID))
      if let encryptedByteCount = description.child(named: "encryptLen").flatMap({ Int($0.text) }) {
        guard encryptedByteCount >= 0, encryptedByteCount <= bytes.count else {
          throw CameraError.malformedResponse
        }
        let decrypted = try cipher.decrypt(Array(bytes[..<encryptedByteCount]))
        bytes.replaceSubrange(..<encryptedByteCount, with: decrypted)
      }
    }
    return bytes
  }

  /// Asks the camera to stop the live stream and waits for it to agree.
  func stopVideo(from stream: VideoStream, cipher: BCCipher, number: UInt16) async throws {
    let request = """
      <?xml version="1.0" encoding="UTF-8" ?>
      <body>
      <Preview version="1.1">
      <channelId>0</channelId>
      <handle>\(Self.handle(for: stream))</handle>
      </Preview>
      </body>

      """
    try await send(
      BCMessage(
        id: Self.stopVideoMessageID,
        streamType: stream == .main ? 0 : 1,
        number: number,
        payload: try cipher.encrypt(Array(request.utf8))
      )
    )
    let reply = try await nextMessage(withID: Self.stopVideoMessageID)
    guard reply.responseCode == 200 else {
      throw CameraError.requestFailed(messageID: reply.id, responseCode: reply.responseCode)
    }
  }

  /// Asks the camera for a still image and collects it.
  func captureStill(from stream: VideoStream, cipher: BCCipher, number: UInt16) async throws
    -> StillImage
  {
    let requestXML = """
      <?xml version="1.0" encoding="UTF-8" ?>
      <body>
      <Snap version="1.1">
      <channelId>0</channelId>
      <logicChannel>0</logicChannel>
      <time>0</time>
      <fullFrame>0</fullFrame>
      <streamType>\(stream == .main ? "main" : "sub")</streamType>
      </Snap>
      </body>

      """
    try await send(
      BCMessage(
        id: Self.snapshotMessageID,
        number: number,
        extensionBytes: try cipher.encrypt(Array(Self.channelExtensionXML.utf8)),
        payload: try cipher.encrypt(Array(requestXML.utf8))
      )
    )

    var fileName = ""
    var expectedByteCount: Int?
    var bytes: [UInt8] = []
    var hasSeenBinary = false
    while true {
      let message = try await nextMessage(withID: Self.snapshotMessageID)
      guard message.responseCode == 200 || message.responseCode == 201 else {
        throw CameraError.requestFailed(messageID: message.id, responseCode: message.responseCode)
      }
      // A message is image data when its extension says so. One without an extension is the
      // reply that announces the image, or, once image data has started, more of it.
      var isBinary = false
      var encryptedByteCount: Int?
      var announcement: XMLNode?
      if !message.extensionBytes.isEmpty {
        let description = try Self.xml(
          cipher.decrypt(message.extensionBytes, offset: message.channelID))
        isBinary = description.child(named: "binaryData")?.text == "1"
        encryptedByteCount = description.child(named: "encryptLen").flatMap { Int($0.text) }
      }
      if !isBinary, !message.payload.isEmpty {
        let body = try? Self.xml(cipher.decrypt(message.payload, offset: message.channelID))
        announcement = body?.child(named: "Snap")
        guard announcement != nil || (hasSeenBinary && message.extensionBytes.isEmpty) else {
          throw CameraError.malformedResponse
        }
        isBinary = announcement == nil
      }
      if let announcement {
        guard
          let size = announcement.child(named: "pictureSize").flatMap({ Int($0.text) }),
          size >= bytes.count, size <= Self.maximumImageByteCount
        else { throw CameraError.malformedResponse }
        expectedByteCount = size
        fileName = announcement.child(named: "fileName")?.text ?? ""
      } else if isBinary {
        hasSeenBinary = true
        var chunk = message.payload
        if case .aes(_, encryptsBinary: true) = cipher, let encryptedByteCount {
          guard encryptedByteCount >= 0, encryptedByteCount <= chunk.count else {
            throw CameraError.malformedResponse
          }
          let decrypted = try cipher.decrypt(Array(chunk[..<encryptedByteCount]))
          chunk.replaceSubrange(..<encryptedByteCount, with: decrypted)
        }
        guard bytes.count + chunk.count <= expectedByteCount ?? Self.maximumImageByteCount else {
          throw CameraError.malformedResponse
        }
        bytes.append(contentsOf: chunk)
      }
      if message.responseCode == 201 { break }
    }
    guard let expectedByteCount, bytes.count == expectedByteCount else {
      throw CameraError.incompleteImage(
        expectedByteCount: expectedByteCount ?? 0,
        receivedByteCount: bytes.count
      )
    }
    return StillImage(bytes: bytes, fileName: fileName)
  }

  /// Returns the next message with `id`, and with `number` when one is given, answering
  /// keep-alives and skipping everything else.
  private func nextMessage(withID id: UInt32, number: UInt16? = nil) async throws -> BCMessage {
    for try await message in messages {
      if message.id == Self.floodlightStatusMessageID {
        pushes.floodlight.withLock { kept in
          kept.append(message)
          kept.removeFirst(max(0, kept.count - Self.keptFloodlightMessages))
        }
      }
      if message.id == id, number == nil || message.number == number { return message }
      if message.id == Self.keepAliveMessageID {
        try await send(
          BCMessage(
            id: message.id,
            channelID: message.channelID,
            streamType: message.streamType,
            number: message.number,
            responseCode: 200
          )
        )
      }
    }
    throw CameraError.connectionClosed
  }

  /// The declaration every XML document the camera exchanges starts with.
  private static let declaration = #"<?xml version="1.0" encoding="UTF-8" ?>"#

  /// The handle the camera expects for each stream.
  private static func handle(for stream: VideoStream) -> Int {
    stream == .main ? 0 : 256
  }

  /// The extension that names channel 0, which requests about the camera itself carry.
  private static let channelExtensionXML = """
    <?xml version="1.0" encoding="UTF-8" ?>
    <Extension version="1.1">
    <channelId>0</channelId>
    </Extension>

    """

  private static func xml(_ bytes: [UInt8]) throws -> XMLNode {
    guard
      let text = String(validating: bytes, as: UTF8.self),
      let root = XMLNode(parsing: text)
    else { throw CameraError.malformedResponse }
    return root
  }
}
