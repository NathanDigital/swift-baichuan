import Synchronization
import Testing

@testable import Baichuan

/// Carries messages between a session and a ``FakeCamera`` and records what the session sends.
private actor FakeLink {
  private(set) var sent: [BCMessage] = []
  private let camera: FakeCamera
  private let inbound: AsyncThrowingStream<BCMessage, any Error>.Continuation
  /// When set, the connection closes after this many messages have been sent to the camera.
  private let closesAfter: Int?

  init(
    camera: FakeCamera, inbound: AsyncThrowingStream<BCMessage, any Error>.Continuation,
    closesAfter: Int?
  ) {
    self.camera = camera
    self.inbound = inbound
    self.closesAfter = closesAfter
  }

  func send(_ message: BCMessage) throws {
    sent.append(message)
    if sent.count == closesAfter {
      inbound.finish(throwing: CameraError.connectionClosed)
      return
    }
    for reply in try camera.replies(to: message) {
      inbound.yield(reply)
    }
  }
}

@Suite struct CameraSessionTests {
  private func makeSession(_ camera: FakeCamera, closesAfter: Int? = nil) -> (
    CameraSession, FakeLink
  ) {
    let (messages, continuation) = AsyncThrowingStream.makeStream(of: BCMessage.self)
    let link = FakeLink(camera: camera, inbound: continuation, closesAfter: closesAfter)
    return (CameraSession(messages: messages, send: { try await link.send($0) }), link)
  }

  @Test func logsInWithHashedCredentials() async throws {
    let camera = FakeCamera()
    let (session, link) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    #expect(cipher == .aes(key: Array("70D5996F158CCC67".utf8), encryptsBinary: true))

    let sent = await link.sent
    #expect(sent.count == 2)
    #expect(
      sent[0].encoded() == Captures.bytes(fromHex: "f0debc0a01000000000000000000000012dc1465"))
    #expect(sent[1].messageClass == BCMessage.modernClass)
    #expect(sent[1].number == sent[0].number)
    let text = String(decoding: BCCipher.xor(sent[1].payload, offset: 0), as: UTF8.self)
    #expect(text.hasPrefix(#"<?xml version="1.0" encoding="UTF-8" ?>"#))
    let body = try #require(XMLNode(parsing: text))
    let user = try #require(body.child(named: "LoginUser"))
    #expect(user.child(named: "userName")?.text == "661881F532201670EC438AD3BE2D188")
    #expect(user.child(named: "password")?.text == "FEA71CF9DC003667AB46B7F655E20D6")
    #expect(body.child(named: "LoginNet")?.child(named: "type")?.text == "LAN")
    #expect(!text.contains("example-password"))
  }

  @Test func returnsWhatTheCameraSaysAboutItself() async throws {
    let (session, _) = makeSession(FakeCamera())
    let info = try await session.logIn(username: "admin", password: "example-password").deviceInfo
    #expect(
      info
        == DeviceInfo(
          type: "wifi_solo_ipc",
          category: "IPC",
          channelCount: 1,
          hasSDCard: true,
          resolution: Resolution(width: 3840, height: 2160),
          streams: [
            StreamDescription(
              name: "mainStream", resolution: Resolution(width: 3840, height: 2160),
              defaultFrameRate: 15, defaultBitRate: 2048),
            StreamDescription(
              name: "subStream", resolution: Resolution(width: 896, height: 512),
              defaultFrameRate: 15, defaultBitRate: 672),
          ]
        ))
  }

  @Test func rejectsASuccessfulLoginWithoutDeviceInfo() async {
    var camera = FakeCamera()
    camera.loginReplyXML = "<body><Other /></body>"
    let (session, _) = makeSession(camera)
    await #expect(throws: CameraError.malformedResponse) {
      try await session.logIn(username: "admin", password: "example-password")
    }
  }

  @Test func readsTheBattery() async throws {
    let (session, link) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    let status = try await session.batteryStatus(cipher: cipher, number: 5)
    #expect(
      status
        == BatteryStatus(
          percentage: 100, chargeStatus: .chargeComplete, powerSource: .adapter, voltage: 4181,
          current: 0, temperature: 24, isLowPower: false))

    let request = try #require(await link.sent.first { $0.id == CameraSession.batteryMessageID })
    #expect(request.id == 253)
    #expect(request.number == 5)
    #expect(request.payload.isEmpty)
    let description = String(decoding: try cipher.decrypt(request.extensionBytes), as: UTF8.self)
    #expect(XMLNode(parsing: description)?.child(named: "channelId")?.text == "0")
  }

  @Test func readsBatteryStatesItHasNoNameFor() async throws {
    var camera = FakeCamera()
    camera.batteryXML = """
      <body><BatteryInfo version="1.1"><chargeStatus>trickle</chargeStatus>
      <adapterStatus>solarPanel</adapterStatus><batteryPercent>37</batteryPercent>
      <lowPower>1</lowPower></BatteryInfo></body>
      """
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    let status = try await session.batteryStatus(cipher: cipher, number: 2)
    #expect(status.percentage == 37)
    #expect(status.chargeStatus == BatteryStatus.ChargeStatus(rawValue: "trickle"))
    #expect(status.powerSource == .solarPanel)
    #expect(status.isLowPower)
    #expect(status.voltage == 0)
  }

  @Test(arguments: [
    "<body><BatteryInfo><voltage>1</voltage></BatteryInfo></body>", "<body />", "not xml",
  ])
  func rejectsABatteryReplyItCannotRead(xml: String) async throws {
    var camera = FakeCamera()
    camera.batteryXML = xml
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    await #expect(throws: CameraError.malformedResponse) {
      try await session.batteryStatus(cipher: cipher, number: 2)
    }
  }

  @Test func reportsARefusedBatteryRequest() async throws {
    var camera = FakeCamera()
    camera.batteryFailureCode = 400
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    await #expect(throws: CameraError.requestFailed(messageID: 253, responseCode: 400)) {
      try await session.batteryStatus(cipher: cipher, number: 2)
    }
  }

  @Test func reportsARejectedLoginWithTheAttemptsLeft() async {
    let (session, link) = makeSession(FakeCamera())
    await #expect(throws: CameraError.loginRejected(remainingAttempts: 9)) {
      try await session.logIn(username: "admin", password: "wrong")
    }
    // One attempt only: the camera counts failures.
    #expect(await link.sent.count == 2)
  }

  @Test func refusesAnEncryptionSchemeItDoesNotKnow() async {
    var camera = FakeCamera()
    camera.negotiationReply = 0xdd03
    let (session, link) = makeSession(camera)
    await #expect(throws: CameraError.unsupportedEncryption(code: 0xdd03)) {
      try await session.logIn(username: "admin", password: "example-password")
    }
    // The credentials are not sent to a camera whose scheme is unknown.
    #expect(await link.sent.count == 1)
  }

  @Test(arguments: [UInt16(0xdd00), 0xdd01, 0xdd02, 0xdd12])
  func capturesAStillUnderEachEncryptionScheme(negotiationReply: UInt16) async throws {
    var camera = FakeCamera()
    camera.negotiationReply = negotiationReply
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    #expect(cipher == camera.cipher)
    let image = try await session.captureStill(from: .main, cipher: cipher, number: 1)
    #expect(image.bytes == camera.image)
    #expect(image.fileName == "01_20261202095801000.jpg")
  }

  @Test(arguments: [VideoStream.main, .sub])
  func asksForTheRequestedStream(stream: VideoStream) async throws {
    let camera = FakeCamera()
    let (session, link) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    _ = try await session.captureStill(from: stream, cipher: cipher, number: 1)
    let request = try #require(await link.sent.first { $0.id == CameraSession.snapshotMessageID })
    let description = String(decoding: try cipher.decrypt(request.extensionBytes), as: UTF8.self)
    #expect(XMLNode(parsing: description)?.child(named: "channelId")?.text == "0")
    let body = String(decoding: try cipher.decrypt(request.payload), as: UTF8.self)
    let snap = try #require(XMLNode(parsing: body)?.child(named: "Snap"))
    #expect(snap.child(named: "streamType")?.text == (stream == .main ? "main" : "sub"))
  }

  @Test func answersTheKeepAliveAndSkipsOtherPushes() async throws {
    let (session, link) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    _ = try await session.captureStill(from: .main, cipher: cipher, number: 1)
    let answers = await link.sent.filter { $0.id == CameraSession.keepAliveMessageID }
    #expect(answers == [BCMessage(id: 234, number: 0, responseCode: 200)])
  }

  @Test func acceptsImageDataThatArrivesBeforeTheReply() async throws {
    var camera = FakeCamera()
    camera.sendsImageBeforeReply = true
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    #expect(
      try await session.captureStill(from: .main, cipher: cipher, number: 1).bytes == camera.image)
  }

  @Test func rejectsAnImageShorterThanAnnounced() async throws {
    var camera = FakeCamera()
    camera.announcedByteCount = camera.image.count + 1
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    await #expect(
      throws: CameraError.incompleteImage(expectedByteCount: 25_001, receivedByteCount: 25_000)
    ) {
      try await session.captureStill(from: .main, cipher: cipher, number: 1)
    }
  }

  @Test(arguments: [10, CameraSession.maximumImageByteCount + 1])
  func rejectsImageDataThatDisagreesWithTheAnnouncedSize(announcedByteCount: Int) async throws {
    var camera = FakeCamera()
    camera.announcedByteCount = announcedByteCount
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    await #expect(throws: CameraError.malformedResponse) {
      try await session.captureStill(from: .main, cipher: cipher, number: 1)
    }
  }

  @Test func reportsARefusedSnapshot() async throws {
    var camera = FakeCamera()
    camera.snapshotFailureCode = 400
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    await #expect(throws: CameraError.requestFailed(messageID: 109, responseCode: 400)) {
      try await session.captureStill(from: .main, cipher: cipher, number: 1)
    }
  }

  @Test(arguments: [(VideoStream.main, "mainStream", "0", UInt8(0)), (.sub, "subStream", "256", 1)])
  func asksForALiveStream(stream: VideoStream, name: String, handle: String, streamType: UInt8)
    async throws
  {
    let (session, link) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    try await session.startVideo(from: stream, cipher: cipher, number: 7)
    let request = try #require(await link.sent.last)
    #expect(request.id == 3)
    #expect(request.number == 7)
    #expect(request.streamType == streamType)
    #expect(request.extensionBytes.isEmpty)
    let body = String(decoding: try cipher.decrypt(request.payload), as: UTF8.self)
    let preview = try #require(XMLNode(parsing: body)?.child(named: "Preview"))
    #expect(preview.child(named: "channelId")?.text == "0")
    #expect(preview.child(named: "handle")?.text == handle)
    #expect(preview.child(named: "streamType")?.text == name)
  }

  @Test func decryptsOnlyTheStartOfEachMediaPacket() async throws {
    let camera = FakeCamera()
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    try await session.startVideo(from: .sub, cipher: cipher, number: 7)
    // Info, then key frame in two messages, audio in one, delta frame in one.
    var parser = BcMediaParser()
    var packets: [MediaPacket] = []
    var messageLengths: [Int] = []
    while packets.count < MediaFixtures.packets.count {
      let bytes = try await session.nextMediaBytes(cipher: cipher, number: 7)
      messageLengths.append(bytes.count)
      packets += parser.append(bytes)
    }
    #expect(packets == MediaFixtures.packets)
    #expect(messageLengths == [32, 1024, MediaFixtures.keyFrame.count - 1024, 528, 384])
  }

  @Test func skipsMessagesOfAnEarlierStream() async throws {
    let (session, _) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    try await session.startVideo(from: .sub, cipher: cipher, number: 7)
    try await session.startVideo(from: .sub, cipher: cipher, number: 9)
    // The first stream's five messages are still waiting; the second stream's reader passes them by.
    #expect(try await session.nextMediaBytes(cipher: cipher, number: 9) == MediaFixtures.info)
  }

  @Test func stopsALiveStreamPastWhatIsStillArriving() async throws {
    let (session, link) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    try await session.startVideo(from: .sub, cipher: cipher, number: 7)
    try await session.stopVideo(from: .sub, cipher: cipher, number: 8)
    let request = try #require(await link.sent.last { $0.id == CameraSession.stopVideoMessageID })
    #expect(request.number == 8)
    #expect(request.streamType == 1)
    let body = String(decoding: try cipher.decrypt(request.payload), as: UTF8.self)
    let preview = try #require(XMLNode(parsing: body)?.child(named: "Preview"))
    #expect(preview.child(named: "handle")?.text == "256")
    #expect(preview.child(named: "streamType") == nil)
    // The connection is still usable afterwards.
    #expect(try await session.batteryStatus(cipher: cipher, number: 9).percentage == 100)
  }

  @Test func reportsARefusedLiveStream() async throws {
    var camera = FakeCamera()
    camera.videoFailureCode = 400
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    try await session.startVideo(from: .main, cipher: cipher, number: 7)
    await #expect(throws: CameraError.requestFailed(messageID: 3, responseCode: 400)) {
      try await session.nextMediaBytes(cipher: cipher, number: 7)
    }
  }

  @Test func rejectsAnEncryptedLengthBeyondThePayload() async throws {
    let (messages, continuation) = AsyncThrowingStream.makeStream(of: BCMessage.self)
    let session = CameraSession(messages: messages) { _ in }
    let cipher = BCCipher.aes(key: Array("70D5996F158CCC67".utf8), encryptsBinary: true)
    let description = "<Extension><encryptLen>9</encryptLen><binaryData>1</binaryData></Extension>"
    continuation.yield(
      BCMessage(
        id: 3, number: 7, responseCode: 200, messageClass: 0,
        extensionBytes: try cipher.encrypt(Array(description.utf8)), payload: [1, 2, 3]))
    await #expect(throws: CameraError.malformedResponse) {
      try await session.nextMediaBytes(cipher: cipher, number: 7)
    }
  }

  @Test func readsTheInfraredAndStatusLights() async throws {
    let (session, link) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    let state = try await session.ledState(cipher: cipher, number: 3)
    #expect(state == LEDState(infraredMode: .auto, infraredBrightness: 100, isStatusLightOn: true))
    let request = try #require(await link.sent.first { $0.id == CameraSession.ledStateMessageID })
    #expect(request.number == 3)
    #expect(request.payload.isEmpty)
    #expect(!request.extensionBytes.isEmpty)
  }

  @Test(arguments: [
    LEDState.InfraredMode.off, .on, .auto, LEDState.InfraredMode(rawValue: "other"),
  ])
  func setsTheInfraredModeAndKeepsTheOtherSettings(mode: LEDState.InfraredMode) async throws {
    let camera = FakeCamera()
    let (session, link) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    try await session.setInfraredMode(mode, cipher: cipher, number: 3)
    let stored = camera.lights.ledState.withLock { $0 }
    #expect(
      stored.children == [
        XMLNode(name: "channelId", text: "0"),
        XMLNode(name: "ledVersion", text: "2"),
        XMLNode(name: "IRLedBrightness", text: "100"),
        XMLNode(name: "state", text: mode.rawValue),
        XMLNode(name: "lightState", text: "open"),
      ])
    #expect(try await session.ledState(cipher: cipher, number: 5).infraredMode == mode)
    let numbers = await link.sent.filter { [208, 209].contains($0.id) }.map(\.number)
    #expect(numbers == [3, 4, 5])
  }

  @Test func reportsARefusedLightRequest() async throws {
    var camera = FakeCamera()
    camera.ledFailureCode = 405
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    await #expect(throws: CameraError.requestFailed(messageID: 208, responseCode: 405)) {
      try await session.ledState(cipher: cipher, number: 3)
    }
    await #expect(throws: CameraError.requestFailed(messageID: 208, responseCode: 405)) {
      try await session.setInfraredMode(.off, cipher: cipher, number: 4)
    }
  }

  @Test func readsTheFloodlightFromTheStatusTheCameraPushes() async throws {
    let camera = FakeCamera()
    camera.lights.floodlightIsOn.withLock { $0 = true }
    let (session, link) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    let sentBefore = await link.sent.count
    #expect(try await session.isFloodlightOn(cipher: cipher))
    // Asking again needs no new status, and neither time is anything asked of the camera
    // beyond answering its keep-alive.
    #expect(try await session.isFloodlightOn(cipher: cipher))
    #expect(
      await link.sent.dropFirst(sentBefore).allSatisfy { $0.id == CameraSession.keepAliveMessageID }
    )
  }

  @Test func remembersAFloodlightStatusThatPassedDuringAnotherRequest() async throws {
    let (session, _) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    // The battery request reads past the statuses pushed after login.
    _ = try await session.batteryStatus(cipher: cipher, number: 2)
    #expect(try await session.isFloodlightOn(cipher: cipher) == false)
  }

  @Test func switchesTheFloodlightAndWaitsForTheCameraToReportIt() async throws {
    let camera = FakeCamera()
    let (session, link) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    try await session.setFloodlight(on: true, cipher: cipher, number: 3)
    #expect(camera.lights.floodlightIsOn.withLock { $0 })
    #expect(try await session.isFloodlightOn(cipher: cipher))

    let request = try #require(await link.sent.first { $0.id == CameraSession.floodlightMessageID })
    #expect(request.number == 3)
    let body = String(decoding: try cipher.decrypt(request.payload), as: UTF8.self)
    let manual = try #require(XMLNode(parsing: body)?.child(named: "FloodlightManual"))
    #expect(manual.child(named: "channelId")?.text == "0")
    #expect(manual.child(named: "status")?.text == "1")

    try await session.setFloodlight(on: false, cipher: cipher, number: 4)
    #expect(try await session.isFloodlightOn(cipher: cipher) == false)
  }

  @Test func switchingTheFloodlightToItsCurrentStateDoesNotWaitForAStatus() async throws {
    let (session, _) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password").cipher
    // The camera reports nothing when nothing changes; waiting for a status would never end.
    try await session.setFloodlight(on: false, cipher: cipher, number: 3)
    #expect(try await session.isFloodlightOn(cipher: cipher) == false)
  }

  @Test func reportsAClosedConnection() async {
    let (session, _) = makeSession(FakeCamera(), closesAfter: 1)
    await #expect(throws: CameraError.connectionClosed) {
      try await session.logIn(username: "admin", password: "example-password")
    }
  }

  @Test func rejectsAReplyItCannotRead() async {
    let (messages, continuation) = AsyncThrowingStream.makeStream(of: BCMessage.self)
    let session = CameraSession(messages: messages) { message in
      continuation.yield(
        BCMessage(
          id: 1, number: 0, responseCode: 0xdd12, messageClass: BCMessage.negotiationReplyClass,
          payload: [0xff, 0x00, 0x12]))
    }
    await #expect(throws: CameraError.malformedResponse) {
      try await session.logIn(username: "admin", password: "example-password")
    }
  }
}
