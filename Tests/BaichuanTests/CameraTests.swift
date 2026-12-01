import Testing

@testable import Baichuan

/// Runs the public API over real UDP sockets on the loopback interface against a fake camera.
@Suite struct CameraTests {
  /// Plays a camera on `socket` until the client disconnects.
  private static func serve(_ camera: FakeCamera, on socket: UDPSocket) async throws {
    let deviceID: Int32 = 416
    var stream: ReliableStream?
    var parser = BCMessageParser()
    for await datagram in socket.inbound {
      if let discovery = try? DiscoveryDatagram(decoding: datagram.bytes) {
        let root = XMLNode(parsing: discovery.xml)
        if root?.child(named: "C2D_DISC") != nil { return }
        guard
          let clientID = root?.child(named: "C2D_C")?.child(named: "cid").flatMap({ Int32($0.text) }
          )
        else { continue }
        if stream == nil { stream = ReliableStream(localID: deviceID, remoteID: clientID) }
        let reply =
          "<P2P>\n<D2C_C_R>\n<rsp>0</rsp>\n<cid>\(clientID)</cid>\n<did>\(deviceID)</did>\n</D2C_C_R>\n</P2P>\n"
        let packet = DiscoveryDatagram(transactionID: discovery.transactionID, xml: reply).encoded()
        try await socket.send(Datagram(bytes: packet, endpoint: datagram.endpoint))
        continue
      }
      guard var open = stream else { continue }
      var outgoing: [[UInt8]] = []
      for message in parser.append(open.receive(datagram.bytes)) {
        for reply in try camera.replies(to: message) {
          outgoing += open.send(reply.encoded())
        }
      }
      stream = open
      // Acknowledge only packets that carried data, or the two ends would acknowledge forever.
      if case .data? = StreamDatagram(decoding: datagram.bytes) {
        outgoing.insert(open.acknowledgement, at: 0)
      }
      for packet in outgoing {
        try await socket.send(Datagram(bytes: packet, endpoint: datagram.endpoint))
      }
    }
  }

  private static func client(for socket: UDPSocket, password: String) -> Camera {
    var camera = Camera(uid: "EXAMPLEUID0000", password: password)
    camera.discovery.addresses = ["127.0.0.1"]
    camera.discovery.ports = [socket.localPort]
    camera.discovery.resendInterval = .milliseconds(20)
    camera.discovery.timeout = .seconds(5)
    camera.operationTimeout = .seconds(10)
    return camera
  }

  @Test func capturesAStillOverUDP() async throws {
    var fake = FakeCamera()
    fake.image = (0..<60_000).map { UInt8(truncatingIfNeeded: $0 &* 13) }
    let camera = fake
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { socket in
      async let served: Void = Self.serve(camera, on: socket)
      let image = try await Self.client(for: socket, password: camera.password).captureStill()
      try await served
      #expect(image.bytes == camera.image)
      #expect(image.fileName == "01_20261202095801000.jpg")
    }
  }

  @Test func doesSeveralThingsOverOneConnection() async throws {
    let camera = FakeCamera()
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { socket in
      async let served: Void = Self.serve(camera, on: socket)
      let (info, battery, first, second) = try await Self.client(
        for: socket, password: camera.password
      )
      .withConnection { connection in
        let battery = try await connection.batteryStatus()
        let first = try await connection.captureStill()
        let second = try await connection.captureStill(from: .sub)
        return (connection.deviceInfo, battery, first, second)
      }
      try await served
      #expect(info.type == "wifi_solo_ipc")
      #expect(info.streams.map(\.name) == ["mainStream", "subStream"])
      #expect(battery.percentage == 100)
      #expect(first.bytes == camera.image)
      #expect(second.bytes == camera.image)
    }
  }

  @Test func readsBatteryAndDeviceInfoInOneCallEach() async throws {
    let camera = FakeCamera()
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { socket in
      let client = Self.client(for: socket, password: camera.password)
      async let served: Void = Self.serve(camera, on: socket)
      let battery = try await client.batteryStatus()
      try await served
      #expect(battery.chargeStatus == .chargeComplete)
    }
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { socket in
      let client = Self.client(for: socket, password: camera.password)
      async let served: Void = Self.serve(camera, on: socket)
      let info = try await client.deviceInfo()
      try await served
      #expect(info.resolution == Resolution(width: 3840, height: 2160))
    }
  }

  @Test func reportsARejectedLoginAndStillDisconnects() async throws {
    let camera = FakeCamera()
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { socket in
      async let served: Void = Self.serve(camera, on: socket)
      await #expect(throws: CameraError.loginRejected(remainingAttempts: 9)) {
        try await Self.client(for: socket, password: "wrong").captureStill()
      }
      // `serve` returns only when the client's disconnect arrives.
      try await served
    }
  }

  @Test func timesOutWhenTheCameraStopsAnswering() async throws {
    var fake = FakeCamera()
    fake.negotiationReply = 0xdd12
    let camera = fake
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { socket in
      // A camera that completes the handshake and then says nothing.
      async let served: Void = {
        for await datagram in socket.inbound {
          guard let discovery = try? DiscoveryDatagram(decoding: datagram.bytes) else { continue }
          let root = XMLNode(parsing: discovery.xml)
          if root?.child(named: "C2D_DISC") != nil { return }
          guard let cid = root?.child(named: "C2D_C")?.child(named: "cid")?.text else { continue }
          let reply = "<P2P><D2C_C_R><rsp>0</rsp><cid>\(cid)</cid><did>1</did></D2C_C_R></P2P>"
          let packet = DiscoveryDatagram(transactionID: discovery.transactionID, xml: reply)
            .encoded()
          try await socket.send(Datagram(bytes: packet, endpoint: datagram.endpoint))
        }
      }()
      var client = Self.client(for: socket, password: camera.password)
      client.operationTimeout = .milliseconds(200)
      await #expect(throws: CameraError.timedOut) {
        try await client.captureStill()
      }
      try await served
    }
  }
}
