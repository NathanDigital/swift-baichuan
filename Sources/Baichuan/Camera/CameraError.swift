/// Why an operation on a camera failed after the camera was found.
public enum CameraError: Error, Equatable, Sendable {
  /// The camera stopped answering, or did not answer a request in time.
  case timedOut

  /// The camera or the socket closed the connection.
  case connectionClosed

  /// The camera chose an encryption scheme this library does not know.
  case unsupportedEncryption(code: UInt16)

  /// The camera rejected the user name or password.
  ///
  /// The camera counts failed logins; `remainingAttempts` is how many it says are left before it
  /// locks out, when it says. Do not retry with the same credentials.
  case loginRejected(remainingAttempts: Int?)

  /// The camera answered a request with a response code that is not a success.
  case requestFailed(messageID: UInt32, responseCode: UInt16)

  /// The camera sent something that could not be understood.
  case malformedResponse

  /// The camera sent messages faster than they were read, and too many were waiting.
  ///
  /// A live stream must be read as fast as the camera produces it.
  case bufferOverflow

  /// The image data ended before the size the camera announced.
  case incompleteImage(expectedByteCount: Int, receivedByteCount: Int)
}
