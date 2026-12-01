import NIOCore
import NIOPosix

/// A bound UDP socket that can broadcast.
struct UDPSocket: Sendable {
  private typealias Envelope = AddressedEnvelope<ByteBuffer>

  /// How many received datagrams may wait to be read before the oldest are dropped.
  static let inboundBufferLimit = 1024

  /// The local port the socket is bound to.
  let localPort: Int

  /// The datagrams the socket receives; it ends when the socket closes.
  ///
  /// Only one task may read it at a time, and cancelling that task ends it.
  let inbound: AsyncStream<Datagram>

  private let outbound: NIOAsyncChannelOutboundWriter<Envelope>

  /// Sends one datagram to its endpoint.
  func send(_ datagram: Datagram) async throws {
    let address = try SocketAddress(ipAddress: datagram.endpoint.host, port: datagram.endpoint.port)
    try await outbound.write(
      Envelope(remoteAddress: address, data: ByteBuffer(bytes: datagram.bytes)))
  }

  /// Binds a socket to `host` and an unused port, runs `body` with it, then closes it.
  static func withSocket<Result: Sendable>(
    boundTo host: String = "0.0.0.0",
    _ body: (UDPSocket) async throws -> Result
  ) async throws -> Result {
    let channel = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .channelOption(.socketOption(.so_broadcast), value: 1)
      .bind(host: host, port: 0) { channel in
        channel.eventLoop.makeCompletedFuture {
          try NIOAsyncChannel<Envelope, Envelope>(wrappingChannelSynchronously: channel)
        }
      }
    let localPort = channel.channel.localAddress?.port ?? 0
    return try await channel.executeThenClose { inbound, outbound in
      let (datagrams, continuation) = AsyncStream.makeStream(
        of: Datagram.self,
        bufferingPolicy: .bufferingNewest(inboundBufferLimit)
      )
      return try await withThrowingTaskGroup(of: Void.self) { group in
        defer { group.cancelAll() }
        group.addTask {
          defer { continuation.finish() }
          for try await envelope in inbound {
            guard let host = envelope.remoteAddress.ipAddress,
              let port = envelope.remoteAddress.port
            else { continue }
            let endpoint = Endpoint(host: host, port: port)
            continuation.yield(Datagram(bytes: Array(buffer: envelope.data), endpoint: endpoint))
          }
        }
        return try await body(
          UDPSocket(localPort: localPort, inbound: datagrams, outbound: outbound))
      }
    }
  }
}
