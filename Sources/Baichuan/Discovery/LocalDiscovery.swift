/// Performs the BcUDP discovery handshake with a camera on the local network.
///
/// The camera is found by its UID, not its address: a sleeping battery camera answers nothing
/// sent to its own address, so the request is broadcast.
public struct LocalDiscovery: Sendable {
  /// The settings of a handshake.
  public struct Configuration: Sendable {
    /// The IPv4 addresses the request is sent to; host names are not resolved.
    ///
    /// Add a camera's own address only when it is known to be awake and reachable. A send that
    /// the system rejects, as it does for a sleeping camera's address, can close the socket and
    /// fail the handshake with ``DiscoveryError/socketClosed``.
    public var addresses = ["255.255.255.255"]

    /// The UDP ports the request is sent to at each address.
    public var ports = [2018, 2015]

    /// How long to wait before sending the request again.
    ///
    /// The default is the official app's. A sleeping battery camera answered in about 2 seconds
    /// at 200 milliseconds or less, and in 7 to 20 seconds at 500 milliseconds.
    public var resendInterval: Duration = .milliseconds(100)

    /// How long to wait for the camera before giving up.
    ///
    /// A sleeping battery camera usually answers in about 2 seconds.
    public var timeout: Duration = .seconds(30)

    /// Creates the default settings.
    public init() {}
  }

  /// The settings this handshake uses.
  public var configuration: Configuration

  /// Creates a handshake with the given settings.
  public init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
  }

  /// Performs the handshake with a camera, then closes the connection again.
  ///
  /// - Parameter uid: The camera's UID, as the Reolink app shows it.
  /// - Returns: What the camera answered and where it answered from.
  /// - Throws: ``DiscoveryError`` when the camera refuses or does not answer, or an error from
  ///   the socket.
  public func performHandshake(withCameraUID uid: String) async throws -> DiscoveredCamera {
    let configuration = self.configuration
    return try await UDPSocket.withSocket { socket in
      let camera = try await Self.connect(
        toCameraWithUID: uid, over: socket, configuration: configuration)
      await Self.disconnect(from: camera, over: socket)
      return camera
    }
  }

  /// Performs the handshake over `socket` and leaves the connection open.
  static func connect(
    toCameraWithUID uid: String,
    over socket: UDPSocket,
    configuration: Configuration
  ) async throws -> DiscoveredCamera {
    let targets = configuration.addresses.flatMap { address in
      configuration.ports.map { Endpoint(host: address, port: $0) }
    }
    let request = ConnectRequest(
      uid: uid,
      clientPort: socket.localPort,
      clientID: Int32.random(in: 1...Int32.max)
    )
    return try await DiscoveryHandshake.perform(
      request: request,
      transactionID: UInt32.random(in: 1...255),
      targets: targets,
      resendInterval: configuration.resendInterval,
      timeout: configuration.timeout,
      inbound: socket.inbound,
      send: socket.send
    )
  }

  /// Tells `camera` the connection is over; a failure to send is ignored.
  static func disconnect(from camera: DiscoveredCamera, over socket: UDPSocket) async {
    let request = DisconnectRequest(clientID: camera.clientID, deviceID: camera.deviceID)
    let packet = DiscoveryDatagram(transactionID: UInt32.random(in: 1...255), xml: request.xml)
      .encoded()
    let endpoint = Endpoint(host: camera.host, port: camera.port)
    try? await socket.send(Datagram(bytes: packet, endpoint: endpoint))
  }
}

/// A camera that accepted a discovery handshake.
public struct DiscoveredCamera: Equatable, Sendable {
  /// The IP address the camera answered from.
  public var host: String

  /// The UDP port the camera answered from, which carries all later traffic.
  public var port: Int

  /// The id the client chose for the connection.
  public var clientID: Int32

  /// The id the camera chose for the connection.
  public var deviceID: Int32

  /// Creates a description of a camera's answer.
  public init(host: String, port: Int, clientID: Int32, deviceID: Int32) {
    self.host = host
    self.port = port
    self.clientID = clientID
    self.deviceID = deviceID
  }
}

/// Why a discovery handshake failed.
public enum DiscoveryError: Error, Equatable, Sendable {
  /// No camera answered within the timeout.
  case timedOut

  /// The camera answered with a response code other than zero.
  case refused(code: Int32)

  /// The socket closed before a camera answered.
  case socketClosed
}
