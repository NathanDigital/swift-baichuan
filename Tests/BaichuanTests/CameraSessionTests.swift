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
    let cipher = try await session.logIn(username: "admin", password: "example-password")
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
    let cipher = try await session.logIn(username: "admin", password: "example-password")
    #expect(cipher == camera.cipher)
    let image = try await session.captureStill(from: .main, cipher: cipher)
    #expect(image.bytes == camera.image)
    #expect(image.fileName == "01_20261202095801000.jpg")
  }

  @Test(arguments: [VideoStream.main, .sub])
  func asksForTheRequestedStream(stream: VideoStream) async throws {
    let camera = FakeCamera()
    let (session, link) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password")
    _ = try await session.captureStill(from: stream, cipher: cipher)
    let request = try #require(await link.sent.first { $0.id == CameraSession.snapshotMessageID })
    let description = String(decoding: try cipher.decrypt(request.extensionBytes), as: UTF8.self)
    #expect(XMLNode(parsing: description)?.child(named: "channelId")?.text == "0")
    let body = String(decoding: try cipher.decrypt(request.payload), as: UTF8.self)
    let snap = try #require(XMLNode(parsing: body)?.child(named: "Snap"))
    #expect(snap.child(named: "streamType")?.text == (stream == .main ? "main" : "sub"))
  }

  @Test func answersTheKeepAliveAndSkipsOtherPushes() async throws {
    let (session, link) = makeSession(FakeCamera())
    let cipher = try await session.logIn(username: "admin", password: "example-password")
    _ = try await session.captureStill(from: .main, cipher: cipher)
    let answers = await link.sent.filter { $0.id == CameraSession.keepAliveMessageID }
    #expect(answers == [BCMessage(id: 234, number: 0, responseCode: 200)])
  }

  @Test func acceptsImageDataThatArrivesBeforeTheReply() async throws {
    var camera = FakeCamera()
    camera.sendsImageBeforeReply = true
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password")
    #expect(try await session.captureStill(from: .main, cipher: cipher).bytes == camera.image)
  }

  @Test func rejectsAnImageShorterThanAnnounced() async throws {
    var camera = FakeCamera()
    camera.announcedByteCount = camera.image.count + 1
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password")
    await #expect(
      throws: CameraError.incompleteImage(expectedByteCount: 25_001, receivedByteCount: 25_000)
    ) {
      try await session.captureStill(from: .main, cipher: cipher)
    }
  }

  @Test(arguments: [10, CameraSession.maximumImageByteCount + 1])
  func rejectsImageDataThatDisagreesWithTheAnnouncedSize(announcedByteCount: Int) async throws {
    var camera = FakeCamera()
    camera.announcedByteCount = announcedByteCount
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password")
    await #expect(throws: CameraError.malformedResponse) {
      try await session.captureStill(from: .main, cipher: cipher)
    }
  }

  @Test func reportsARefusedSnapshot() async throws {
    var camera = FakeCamera()
    camera.snapshotFailureCode = 400
    let (session, _) = makeSession(camera)
    let cipher = try await session.logIn(username: "admin", password: "example-password")
    await #expect(throws: CameraError.requestFailed(messageID: 109, responseCode: 400)) {
      try await session.captureStill(from: .main, cipher: cipher)
    }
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
