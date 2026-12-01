import Testing

@testable import Baichuan

/// A stand-in for the network: it records what the handshake sends and plays a camera's part.
private actor FakeNetwork {
  struct Unreachable: Error {}

  private(set) var sent: [Datagram] = []
  private let inbound: AsyncStream<Datagram>.Continuation
  private let respond: @Sendable (_ sendCount: Int, _ datagram: Datagram) -> [Datagram]
  private let unreachableHosts: Set<String>

  init(
    inbound: AsyncStream<Datagram>.Continuation,
    unreachableHosts: Set<String> = [],
    respond: @escaping @Sendable (_ sendCount: Int, _ datagram: Datagram) -> [Datagram] = { _, _ in
      []
    }
  ) {
    self.inbound = inbound
    self.unreachableHosts = unreachableHosts
    self.respond = respond
  }

  func send(_ datagram: Datagram) throws {
    guard !unreachableHosts.contains(datagram.endpoint.host) else { throw Unreachable() }
    sent.append(datagram)
    for reply in respond(sent.count, datagram) {
      inbound.yield(reply)
    }
  }
}

@Suite struct DiscoveryHandshakeTests {
  static let camera = Endpoint(host: "192.0.2.10", port: 23328)
  static let targets = [
    Endpoint(host: "192.0.2.10", port: 2018), Endpoint(host: "255.255.255.255", port: 2015),
  ]
  static let request = ConnectRequest(uid: "EXAMPLEUID0000", clientPort: 50000, clientID: 1234)

  static func reply(responseCode: Int32 = 0, clientID: Int32 = 1234, deviceID: Int32? = 416)
    -> Datagram
  {
    let did = deviceID.map { "<did>\($0)</did>" } ?? ""
    let xml =
      "<P2P>\n<D2C_C_R>\n<rsp>\(responseCode)</rsp>\n<cid>\(clientID)</cid>\n\(did)\n</D2C_C_R>\n</P2P>\n"
    return Datagram(
      bytes: DiscoveryDatagram(transactionID: 9, xml: xml).encoded(), endpoint: camera)
  }

  private func perform(
    on network: FakeNetwork,
    inbound: AsyncStream<Datagram>,
    timeout: Duration = .seconds(5)
  ) async throws -> DiscoveredCamera {
    try await DiscoveryHandshake.perform(
      request: Self.request,
      transactionID: 9,
      targets: Self.targets,
      resendInterval: .milliseconds(5),
      timeout: timeout,
      inbound: inbound,
      send: { try await network.send($0) }
    )
  }

  @Test func returnsTheCameraThatAnswers() async throws {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation) { _, _ in [Self.reply()] }
    let camera = try await perform(on: network, inbound: inbound)
    #expect(
      camera == DiscoveredCamera(host: "192.0.2.10", port: 23328, clientID: 1234, deviceID: 416))
  }

  @Test func sendsTheConnectRequestToEveryTarget() async throws {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation) { count, _ in count == 2 ? [Self.reply()] : []
    }
    _ = try await perform(on: network, inbound: inbound)
    let sent = await network.sent
    #expect(sent.prefix(2).map(\.endpoint) == Self.targets)
    let datagram = try DiscoveryDatagram(decoding: try #require(sent.first).bytes)
    #expect(datagram.transactionID == 9)
    #expect(datagram.xml == Self.request.xml)
  }

  @Test func resendsUntilTheCameraWakes() async throws {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation) { count, _ in count == 7 ? [Self.reply()] : []
    }
    _ = try await perform(on: network, inbound: inbound)
    #expect(await network.sent.count >= 7)
  }

  @Test func ignoresDatagramsThatAreNotItsReply() async throws {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation) { count, _ in
      guard count == 1 else { return [] }
      return [
        Datagram(bytes: [], endpoint: Self.camera),
        Datagram(bytes: [0x3a, 0xcf, 0x87, 0x2a, 0xff], endpoint: Self.camera),
        Datagram(bytes: Captures.heartbeat, endpoint: Self.camera),
        Self.reply(clientID: 999, deviceID: 1),
        Self.reply(deviceID: 77),
      ]
    }
    #expect(try await perform(on: network, inbound: inbound).deviceID == 77)
  }

  @Test func throwsWhenTheCameraRefuses() async {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation) { _, _ in
      [Self.reply(responseCode: -3, deviceID: nil)]
    }
    await #expect(throws: DiscoveryError.refused(code: -3)) {
      try await perform(on: network, inbound: inbound)
    }
  }

  @Test func timesOutWhenNothingAnswers() async {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation)
    await #expect(throws: DiscoveryError.timedOut) {
      try await perform(on: network, inbound: inbound, timeout: .milliseconds(250))
    }
    // More than one round went out; how many depends on how busy the machine is.
    #expect(await network.sent.count > Self.targets.count)
  }

  @Test func carriesOnWhenATargetCannotBeReached() async throws {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation, unreachableHosts: ["192.0.2.10"]) { _, _ in
      [Self.reply()]
    }
    _ = try await perform(on: network, inbound: inbound)
    // A second round may go out before the reply is read, so only the destinations are checked.
    #expect(Set(await network.sent.map(\.endpoint.host)) == ["255.255.255.255"])
  }

  @Test func throwsWhenTheSocketCloses() async {
    let (inbound, continuation) = AsyncStream.makeStream(of: Datagram.self)
    let network = FakeNetwork(inbound: continuation)
    continuation.finish()
    await #expect(throws: DiscoveryError.socketClosed) {
      try await perform(on: network, inbound: inbound)
    }
  }
}
