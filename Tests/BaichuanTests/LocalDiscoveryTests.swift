import Testing

@testable import Baichuan

/// Runs the public API over real UDP sockets on the loopback interface, with this test as the camera.
@Suite struct LocalDiscoveryTests {
  @Test func handshakesWithACameraOverUDPThenDisconnects() async throws {
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { cameraSocket in
      var configuration = LocalDiscovery.Configuration()
      configuration.ports = [cameraSocket.localPort]
      configuration.addresses = ["127.0.0.1"]
      configuration.resendInterval = .milliseconds(20)
      configuration.timeout = .seconds(5)
      let discovery = LocalDiscovery(configuration: configuration)

      async let discovered = discovery.performHandshake(withCameraUID: "EXAMPLEUID0000")

      var clientID: Int32?
      var sawDisconnect = false
      for try await datagram in cameraSocket.inbound {
        let message = try DiscoveryDatagram(decoding: datagram.bytes)
        let root = try #require(XMLNode(parsing: message.xml))
        if let connect = root.child(named: "C2D_C") {
          #expect(connect.child(named: "uid")?.text == "EXAMPLEUID0000")
          #expect(
            connect.child(named: "cli")?.child(named: "port")?.text
              == String(datagram.endpoint.port))
          let cid = try #require(connect.child(named: "cid").flatMap { Int32($0.text) })
          clientID = cid
          let reply =
            "<P2P>\n<D2C_C_R>\n<rsp>0</rsp>\n<cid>\(cid)</cid>\n<did>416</did>\n</D2C_C_R>\n</P2P>\n"
          let packet = DiscoveryDatagram(transactionID: message.transactionID, xml: reply).encoded()
          try await cameraSocket.send(Datagram(bytes: packet, endpoint: datagram.endpoint))
        } else if let disconnect = root.child(named: "C2D_DISC") {
          #expect(disconnect.child(named: "cid")?.text == clientID.map(String.init))
          #expect(disconnect.child(named: "did")?.text == "416")
          sawDisconnect = true
          break
        }
      }

      let camera = try await discovered
      #expect(sawDisconnect)
      #expect(camera.host == "127.0.0.1")
      #expect(camera.port == cameraSocket.localPort)
      #expect(camera.clientID == clientID)
      #expect(camera.deviceID == 416)
    }
  }

  @Test func timesOutWhenNoCameraIsListening() async throws {
    // Bind a socket that never answers, so the port is known to be silent.
    try await UDPSocket.withSocket(boundTo: "127.0.0.1") { silentSocket in
      var configuration = LocalDiscovery.Configuration()
      configuration.ports = [silentSocket.localPort]
      configuration.addresses = ["127.0.0.1"]
      configuration.resendInterval = .milliseconds(10)
      configuration.timeout = .milliseconds(60)
      await #expect(throws: DiscoveryError.timedOut) {
        try await LocalDiscovery(configuration: configuration)
          .performHandshake(withCameraUID: "EXAMPLEUID0000")
      }
    }
  }
}
