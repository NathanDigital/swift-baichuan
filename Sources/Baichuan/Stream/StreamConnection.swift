import Synchronization

/// An open BcUDP connection: it keeps the connection alive and turns datagrams into BC messages.
final class StreamConnection: Sendable {
  /// How often an acknowledgement is sent.
  static let acknowledgementInterval: Duration = .milliseconds(10)

  /// How often unacknowledged packets are sent again.
  static let resendInterval: Duration = .milliseconds(500)

  /// How often a heartbeat is sent.
  static let heartbeatInterval: Duration = .seconds(1)

  /// How long the camera may send nothing before the connection is treated as dead.
  static let silenceLimit: Duration = .seconds(10)

  /// How many received messages may wait to be read before the connection fails.
  static let messageBufferLimit = 512

  private struct State {
    var stream: ReliableStream
    var lastHeard: ContinuousClock.Instant
  }

  /// The messages the camera sends, in order; it ends by throwing a ``CameraError``.
  ///
  /// Only one task may read it at a time, and cancelling that task ends it.
  let messages: AsyncThrowingStream<BCMessage, any Error>

  private let socket: UDPSocket
  private let camera: DiscoveredCamera
  private let endpoint: Endpoint
  private let state: Mutex<State>
  private let continuation: AsyncThrowingStream<BCMessage, any Error>.Continuation

  private init(camera: DiscoveredCamera, socket: UDPSocket) {
    self.camera = camera
    self.socket = socket
    self.endpoint = Endpoint(host: camera.host, port: camera.port)
    let stream = ReliableStream(localID: camera.clientID, remoteID: camera.deviceID)
    self.state = Mutex(State(stream: stream, lastHeard: ContinuousClock.now))
    (self.messages, self.continuation) = AsyncThrowingStream.makeStream(
      of: BCMessage.self,
      bufferingPolicy: .bufferingOldest(Self.messageBufferLimit)
    )
  }

  /// Sends one message to the camera.
  func send(_ message: BCMessage) async throws {
    let datagrams = state.withLock { $0.stream.send(message.encoded()) }
    for datagram in datagrams {
      try await socket.send(Datagram(bytes: datagram, endpoint: endpoint))
    }
  }

  /// Runs `body` with a connection to a camera that has accepted a handshake over `socket`.
  static func withConnection<Result: Sendable>(
    to camera: DiscoveredCamera,
    over socket: UDPSocket,
    _ body: (StreamConnection) async throws -> Result
  ) async throws -> Result {
    let connection = StreamConnection(camera: camera, socket: socket)
    return try await withThrowingTaskGroup(of: Void.self) { group in
      defer {
        group.cancelAll()
        connection.continuation.finish(throwing: CameraError.connectionClosed)
      }
      group.addTask { await connection.receive() }
      group.addTask { await connection.keepAlive() }
      return try await body(connection)
    }
  }

  /// Reads datagrams from the socket until it closes, passing on the messages they complete.
  private func receive() async {
    var parser = BCMessageParser()
    for await datagram in socket.inbound {
      guard datagram.endpoint == endpoint else { continue }
      if let discovery = try? DiscoveryDatagram(decoding: datagram.bytes) {
        if XMLNode(parsing: discovery.xml)?.child(named: "D2C_DISC") != nil {
          break
        }
        state.withLock { $0.lastHeard = ContinuousClock.now }
        continue
      }
      let bytes = state.withLock { state in
        state.lastHeard = ContinuousClock.now
        return state.stream.receive(datagram.bytes)
      }
      for message in parser.append(bytes) {
        if case .dropped = continuation.yield(message) {
          continuation.finish(throwing: CameraError.malformedResponse)
          return
        }
      }
    }
    continuation.finish(throwing: CameraError.connectionClosed)
  }

  /// Sends acknowledgements, heartbeats and resends until cancelled or the camera falls silent.
  private func keepAlive() async {
    let clock = ContinuousClock()
    var nextResend = clock.now + Self.resendInterval
    var nextHeartbeat = clock.now
    var transactionID = UInt32.random(in: 1...250)
    while !Task.isCancelled {
      let now = clock.now
      let (acknowledgement, resends, lastHeard) = state.withLock { state in
        let resends = now >= nextResend ? state.stream.unacknowledgedDatagrams : []
        return (state.stream.acknowledgement, resends, state.lastHeard)
      }
      guard now - lastHeard < Self.silenceLimit else {
        continuation.finish(throwing: CameraError.timedOut)
        return
      }
      var datagrams = [acknowledgement] + resends
      if now >= nextResend { nextResend = now + Self.resendInterval }
      if now >= nextHeartbeat {
        nextHeartbeat = now + Self.heartbeatInterval
        transactionID = transactionID % 250 + 1
        let heartbeat = HeartbeatRequest(clientID: camera.clientID, deviceID: camera.deviceID)
        datagrams.append(
          DiscoveryDatagram(transactionID: transactionID, xml: heartbeat.xml).encoded())
      }
      for datagram in datagrams {
        try? await socket.send(Datagram(bytes: datagram, endpoint: endpoint))
      }
      try? await clock.sleep(for: Self.acknowledgementInterval)
    }
  }
}
