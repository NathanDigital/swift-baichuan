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

  /// How long logging in and fetching an image may each take once the camera has been found.
  public var operationTimeout: Duration = .seconds(30)

  /// Creates a description of a camera; nothing is sent until an operation is called.
  public init(uid: String, username: String = "admin", password: String) {
    self.uid = uid
    self.username = username
    self.password = password
  }

  /// Wakes the camera, logs in, fetches one still image and disconnects.
  ///
  /// - Parameter stream: Which of the camera's streams the image is taken from.
  /// - Returns: The image, as the JPEG file the camera produced.
  /// - Throws: ``DiscoveryError`` when the camera cannot be found, ``CameraError`` when it is
  ///   found and the login or the request fails, or an error from the socket. A rejected login
  ///   is never retried, because the camera counts failures.
  public func captureStill(from stream: VideoStream = .main) async throws -> StillImage {
    let camera = self
    return try await UDPSocket.withSocket { socket in
      let discovered = try await LocalDiscovery.connect(
        toCameraWithUID: camera.uid,
        over: socket,
        configuration: camera.discovery
      )
      let result: Result<StillImage, any Error>
      do {
        let image = try await CameraConnection.withConnection(to: discovered, over: socket) {
          connection in
          let session = CameraSession(messages: connection.messages, send: connection.send)
          let cipher = try await withTimeout(camera.operationTimeout) {
            try await session.logIn(username: camera.username, password: camera.password)
          }
          return try await withTimeout(camera.operationTimeout) {
            try await session.captureStill(from: stream, cipher: cipher)
          }
        }
        result = .success(image)
      } catch {
        result = .failure(error)
      }
      await LocalDiscovery.disconnect(from: discovered, over: socket)
      return try result.get()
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
