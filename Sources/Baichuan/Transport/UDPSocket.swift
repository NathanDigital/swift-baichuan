import NIOCore
import NIOPosix

/// A bound UDP socket that can broadcast.
struct UDPSocket: Sendable {
  private typealias Envelope = AddressedEnvelope<ByteBuffer>

  /// The datagrams the socket receives.
  struct Inbound: AsyncSequence, Sendable {
    fileprivate let stream: NIOAsyncChannelInboundStream<AddressedEnvelope<ByteBuffer>>

    /// Creates the iterator; the socket supports only one.
    func makeAsyncIterator() -> AsyncIterator {
      AsyncIterator(base: stream.makeAsyncIterator())
    }

    /// Iterates over received datagrams.
    struct AsyncIterator: AsyncIteratorProtocol {
      fileprivate var base:
        NIOAsyncChannelInboundStream<AddressedEnvelope<ByteBuffer>>.AsyncIterator

      /// Returns the next datagram, or `nil` once the socket has closed.
      @concurrent mutating func next() async throws -> Datagram? {
        while let envelope = try await base.next() {
          guard let host = envelope.remoteAddress.ipAddress, let port = envelope.remoteAddress.port
          else {
            continue
          }
          return Datagram(
            bytes: Array(buffer: envelope.data), endpoint: Endpoint(host: host, port: port))
        }
        return nil
      }
    }
  }

  /// The local port the socket is bound to.
  let localPort: Int

  /// The datagrams the socket receives.
  let inbound: Inbound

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
      try await body(
        UDPSocket(localPort: localPort, inbound: Inbound(stream: inbound), outbound: outbound))
    }
  }
}
