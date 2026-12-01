/// The transport-independent logic of the discovery handshake.
enum DiscoveryHandshake {
  /// Sends `request` to every target until a camera answers it.
  ///
  /// - Parameters:
  ///   - request: The connect request to send.
  ///   - transactionID: The transaction id to send it under.
  ///   - targets: Where to send it; a failure to send to one target is ignored.
  ///   - resendInterval: How long to wait between rounds of sending.
  ///   - timeout: How long to keep trying before throwing ``DiscoveryError/timedOut``.
  ///   - inbound: The datagrams arriving on the socket the request is sent from.
  ///   - send: Sends one datagram from that socket.
  /// - Returns: The camera that accepted the request.
  static func perform<Inbound: AsyncSequence & Sendable>(
    request: ConnectRequest,
    transactionID: UInt32,
    targets: [Endpoint],
    resendInterval: Duration,
    timeout: Duration,
    inbound: Inbound,
    send: @escaping @Sendable (Datagram) async throws -> Void
  ) async throws -> DiscoveredCamera where Inbound.Element == Datagram {
    let packet = DiscoveryDatagram(transactionID: transactionID, xml: request.xml).encoded()
    return try await withThrowingTaskGroup(of: DiscoveredCamera.self) { group in
      defer { group.cancelAll() }
      group.addTask {
        for try await datagram in inbound {
          guard let reply = connectReply(in: datagram.bytes), reply.clientID == request.clientID
          else {
            continue
          }
          guard reply.responseCode == 0, let deviceID = reply.deviceID else {
            throw DiscoveryError.refused(code: reply.responseCode)
          }
          return DiscoveredCamera(
            host: datagram.endpoint.host,
            port: datagram.endpoint.port,
            clientID: reply.clientID,
            deviceID: deviceID
          )
        }
        throw DiscoveryError.socketClosed
      }
      group.addTask {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
          for target in targets {
            try? await send(Datagram(bytes: packet, endpoint: target))
          }
          try await clock.sleep(until: min(clock.now + resendInterval, deadline))
        }
        throw DiscoveryError.timedOut
      }
      guard let camera = try await group.next() else { throw DiscoveryError.socketClosed }
      return camera
    }
  }

  /// Returns the connect reply in a received packet, or `nil` when it holds anything else.
  static func connectReply(in bytes: [UInt8]) -> ConnectReply? {
    guard let datagram = try? DiscoveryDatagram(decoding: bytes) else { return nil }
    return ConnectReply(xml: datagram.xml)
  }
}
