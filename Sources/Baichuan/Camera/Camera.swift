/// A Reolink camera on the local network, reached over BcUDP.
public struct Camera: Sendable {
  /// The camera's UID, as the Reolink app shows it.
  public var uid: String

  /// The user to log in as.
  public var username: String

  /// The user's password on the camera.
  public var password: String

  /// How the camera is found on the network.
  public var discovery = LocalDiscovery.Configuration()

  /// How long logging in, and each operation after it, may take once the camera has been found.
  public var operationTimeout: Duration = .seconds(30)

  /// Creates a description of a camera; nothing is sent until an operation is called.
  public init(uid: String, username: String = "admin", password: String) {
    self.uid = uid
    self.username = username
    self.password = password
  }

  /// Wakes the camera, logs in, runs `body` with the connection, then disconnects.
  ///
  /// Use this to do several things while the camera is awake; each connection wakes a battery
  /// camera, so one connection costs less power than several.
  ///
  /// - Parameter body: What to do with the connection. The connection must not be used after
  ///   `body` returns.
  /// - Returns: What `body` returns.
  /// - Throws: ``DiscoveryError`` when the camera cannot be found, ``CameraError`` when it is
  ///   found and the login fails, an error from the socket, or what `body` throws. A rejected
  ///   login is never retried, because the camera counts failures.
  public func withConnection<Result: Sendable>(
    _ body: (Connection) async throws -> Result
  ) async throws -> Result {
    let camera = self
    return try await UDPSocket.withSocket { socket in
      let discovered = try await LocalDiscovery.connect(
        toCameraWithUID: camera.uid,
        over: socket,
        configuration: camera.discovery
      )
      let result: Swift.Result<Result, any Error>
      do {
        let value = try await StreamConnection.withConnection(to: discovered, over: socket) {
          stream in
          let session = CameraSession(messages: stream.messages, send: stream.send)
          let login = try await withTimeout(camera.operationTimeout) {
            try await session.logIn(username: camera.username, password: camera.password)
          }
          return try await body(
            Connection(session: session, login: login, timeout: camera.operationTimeout))
        }
        result = .success(value)
      } catch {
        result = .failure(error)
      }
      // Tell the camera even when this task was cancelled, or it would stay awake and keep sending.
      await Task { await LocalDiscovery.disconnect(from: discovered, over: socket) }.value
      return try result.get()
    }
  }

  /// Wakes the camera, logs in, fetches one still image and disconnects.
  ///
  /// - Parameter stream: Which of the camera's streams the image is taken from.
  /// - Returns: The image, as the JPEG file the camera produced.
  /// - Throws: As ``withConnection(_:)`` and ``Connection/captureStill(from:)`` do.
  public func captureStill(from stream: VideoStream = .main) async throws -> StillImage {
    try await withConnection { try await $0.captureStill(from: stream) }
  }

  /// Wakes the camera, logs in, runs `body` with a live stream, then stops it and disconnects.
  ///
  /// - Parameters:
  ///   - stream: Which of the camera's streams to send.
  ///   - body: What to do with the stream; see ``Connection/withVideoStream(from:_:)``.
  /// - Returns: What `body` returns.
  /// - Throws: As ``withConnection(_:)`` and ``Connection/withVideoStream(from:_:)`` do.
  public func withVideoStream<Result: Sendable>(
    from stream: VideoStream = .main,
    _ body: (MediaPacketSequence) async throws -> Result
  ) async throws -> Result {
    try await withConnection { try await $0.withVideoStream(from: stream, body) }
  }

  /// Wakes the camera, logs in, reads the state of its battery and disconnects.
  ///
  /// - Throws: As ``withConnection(_:)`` and ``Connection/batteryStatus()`` do.
  public func batteryStatus() async throws -> BatteryStatus {
    try await withConnection { try await $0.batteryStatus() }
  }

  /// Wakes the camera, logs in, returns what it says about itself and disconnects.
  ///
  /// - Throws: As ``withConnection(_:)`` does.
  public func deviceInfo() async throws -> DeviceInfo {
    try await withConnection { $0.deviceInfo }
  }
}

extension Camera {
  /// A logged-in connection to a camera, valid inside ``Camera/withConnection(_:)``.
  ///
  /// It runs one operation at a time, so it cannot be shared between tasks. After an operation
  /// throws, the connection may be unusable and later operations may throw too.
  public final class Connection {
    /// What the camera said about itself when the user logged in.
    public let deviceInfo: DeviceInfo

    private let session: CameraSession
    private let cipher: BCCipher
    private let timeout: Duration
    private var lastNumber: UInt16 = 0

    init(session: CameraSession, login: CameraSession.Login, timeout: Duration) {
      self.session = session
      self.cipher = login.cipher
      self.deviceInfo = login.deviceInfo
      self.timeout = timeout
    }

    /// Fetches one still image.
    ///
    /// - Parameter stream: Which of the camera's streams the image is taken from.
    /// - Returns: The image, as the JPEG file the camera produced.
    /// - Throws: ``CameraError`` when the request fails or takes longer than the camera's
    ///   ``Camera/operationTimeout``.
    public func captureStill(from stream: VideoStream = .main) async throws -> StillImage {
      let (session, cipher, number) = (self.session, self.cipher, nextNumber())
      return try await withTimeout(timeout) {
        try await session.captureStill(from: stream, cipher: cipher, number: number)
      }
    }

    /// Reads the state of the camera's battery.
    ///
    /// - Throws: ``CameraError`` when the request fails or takes longer than the camera's
    ///   ``Camera/operationTimeout``.
    public func batteryStatus() async throws -> BatteryStatus {
      let (session, cipher, number) = (self.session, self.cipher, nextNumber())
      return try await withTimeout(timeout) {
        try await session.batteryStatus(cipher: cipher, number: number)
      }
    }

    /// Reads the state of the camera's infrared lights and status light.
    ///
    /// - Throws: ``CameraError`` when the request fails or takes longer than the camera's
    ///   ``Camera/operationTimeout``.
    public func ledState() async throws -> LEDState {
      let (session, cipher, number) = (self.session, self.cipher, nextNumber())
      return try await withTimeout(timeout) {
        try await session.ledState(cipher: cipher, number: number)
      }
    }

    /// Sets when the camera's infrared lights are on.
    ///
    /// This changes a setting the camera keeps: it stays as set after the connection ends. The
    /// camera's other light settings are left as they are.
    ///
    /// - Throws: ``CameraError`` when the request fails or takes longer than the camera's
    ///   ``Camera/operationTimeout``.
    public func setInfraredMode(_ mode: LEDState.InfraredMode) async throws {
      let (session, cipher, number) = (self.session, self.cipher, nextNumber())
      _ = nextNumber()
      try await withTimeout(timeout) {
        try await session.setInfraredMode(mode, cipher: cipher, number: number)
      }
    }

    /// Returns whether the camera's floodlight is on.
    ///
    /// - Throws: ``CameraError`` when the connection fails, or ``CameraError/timedOut`` when the
    ///   camera reports no floodlight within the camera's ``Camera/operationTimeout``.
    public func isFloodlightOn() async throws -> Bool {
      let (session, cipher) = (self.session, self.cipher)
      return try await withTimeout(timeout) {
        try await session.isFloodlightOn(cipher: cipher)
      }
    }

    /// Switches the camera's floodlight on or off, returning once the camera reports the change.
    ///
    /// The light does not outlast the connection by long: the camera was found with it off again
    /// after a disconnect.
    ///
    /// - Throws: ``CameraError`` when the request fails or takes longer than the camera's
    ///   ``Camera/operationTimeout``.
    public func setFloodlight(on isOn: Bool) async throws {
      let (session, cipher, number) = (self.session, self.cipher, nextNumber())
      try await withTimeout(timeout) {
        try await session.setFloodlight(on: isOn, cipher: cipher, number: number)
      }
    }

    /// Starts a live stream, runs `body` with it, then stops it.
    ///
    /// The stream runs for as long as `body` does: return from `body`, or cancel the task, to end
    /// it. It keeps a battery camera awake, so end it when nobody is watching.
    ///
    /// - Parameters:
    ///   - stream: Which of the camera's streams to send.
    ///   - body: What to do with the stream. Read it promptly: the camera does not wait for a
    ///     slow reader, and falling too far behind fails with ``CameraError/bufferOverflow``.
    /// - Returns: What `body` returns.
    /// - Throws: ``CameraError`` when the camera refuses or the connection fails, or what `body`
    ///   throws.
    public func withVideoStream<Result: Sendable>(
      from stream: VideoStream = .main,
      _ body: (MediaPacketSequence) async throws -> Result
    ) async throws -> Result {
      let (session, cipher, timeout) = (self.session, self.cipher, self.timeout)
      let number = nextNumber()
      let stopNumber = nextNumber()
      try await session.startVideo(from: stream, cipher: cipher, number: number)
      let result: Swift.Result<Result, any Error>
      do {
        let packets = MediaPacketSequence(
          session: session, cipher: cipher, number: number, timeout: timeout)
        result = .success(try await body(packets))
      } catch {
        result = .failure(error)
      }
      // Stop the stream even when this task was cancelled; a failure to stop is not reported,
      // because disconnecting ends the stream too.
      await Task {
        try? await withTimeout(timeout) {
          try await session.stopVideo(from: stream, cipher: cipher, number: stopNumber)
        }
      }.value
      return try result.get()
    }

    private func nextNumber() -> UInt16 {
      lastNumber &+= 1
      return lastNumber
    }
  }
}

/// One of the video streams a camera offers.
public enum VideoStream: Sendable {
  /// The full-resolution stream.
  case main

  /// The low-resolution stream.
  case sub
}

/// A still image fetched from a camera.
public struct StillImage: Equatable, Sendable {
  /// The image file's bytes; cameras produce JPEG.
  public var bytes: [UInt8]

  /// The name the camera gave the file, which carries its timestamp.
  public var fileName: String

  /// Creates a still image.
  public init(bytes: [UInt8], fileName: String) {
    self.bytes = bytes
    self.fileName = fileName
  }
}

/// Runs `operation`, throwing ``CameraError/timedOut`` if it takes longer than `timeout`.
func withTimeout<Result: Sendable>(
  _ timeout: Duration,
  _ operation: @escaping @Sendable () async throws -> Result
) async throws -> Result {
  try await withThrowingTaskGroup(of: Result.self) { group in
    defer { group.cancelAll() }
    group.addTask { try await operation() }
    group.addTask {
      try await Task.sleep(for: timeout)
      throw CameraError.timedOut
    }
    guard let result = try await group.next() else { throw CameraError.timedOut }
    return result
  }
}

/// The packets of a live stream, in the order the camera sends them.
///
/// It is valid inside the closure it was passed to, and can be iterated once.
public struct MediaPacketSequence: AsyncSequence {
  private let session: CameraSession
  private let cipher: BCCipher
  private let number: UInt16
  private let timeout: Duration

  init(session: CameraSession, cipher: BCCipher, number: UInt16, timeout: Duration) {
    self.session = session
    self.cipher = cipher
    self.number = number
    self.timeout = timeout
  }

  /// Creates the iterator that reads the stream.
  public func makeAsyncIterator() -> AsyncIterator {
    AsyncIterator(session: session, cipher: cipher, number: number, timeout: timeout)
  }

  /// Reads a live stream packet by packet.
  public struct AsyncIterator: AsyncIteratorProtocol {
    private let session: CameraSession
    private let cipher: BCCipher
    private let number: UInt16
    private let timeout: Duration
    private var parser = BcMediaParser()
    private var pending: ArraySlice<MediaPacket> = []

    fileprivate init(session: CameraSession, cipher: BCCipher, number: UInt16, timeout: Duration) {
      self.session = session
      self.cipher = cipher
      self.number = number
      self.timeout = timeout
    }

    /// Returns the next packet of the stream.
    ///
    /// A live stream has no end, so this never returns `nil`; it returns a packet or throws.
    ///
    /// - Throws: ``CameraError`` when the camera refuses the stream, the connection fails, or
    ///   nothing arrives within the camera's ``Camera/operationTimeout``.
    public mutating func next() async throws -> MediaPacket? {
      while pending.isEmpty {
        let (session, cipher, number) = (self.session, self.cipher, self.number)
        let bytes = try await withTimeout(timeout) {
          try await session.nextMediaBytes(cipher: cipher, number: number)
        }
        pending = parser.append(bytes)[...]
      }
      return pending.removeFirst()
    }
  }
}
