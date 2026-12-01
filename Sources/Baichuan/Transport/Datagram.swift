/// An IP address and UDP port.
struct Endpoint: Hashable, Sendable {
  /// The IP address, as text.
  var host: String

  /// The UDP port.
  var port: Int
}

/// The bytes of one UDP packet and the endpoint it came from or is going to.
struct Datagram: Equatable, Sendable {
  /// The packet's payload.
  var bytes: [UInt8]

  /// The sender of a received packet, or the destination of one to send.
  var endpoint: Endpoint
}
