/// `C2D_C`: the client asks a camera, named by UID, to open a connection.
struct ConnectRequest: Equatable, Sendable {
  /// The UID of the camera being asked.
  var uid: String

  /// The UDP port the client is listening on.
  var clientPort: Int

  /// The id the client invents for this connection.
  var clientID: Int32

  /// The largest datagram the client will accept, in bytes.
  var mtu = 1350

  /// The message as XML.
  var xml: String {
    """
    <P2P>
    <C2D_C>
    <uid>\(XMLNode.escape(uid))</uid>
    <cli>
    <port>\(clientPort)</port>
    </cli>
    <cid>\(clientID)</cid>
    <mtu>\(mtu)</mtu>
    <debug>0</debug>
    <p>MAC</p>
    </C2D_C>
    </P2P>

    """
  }
}

/// `D2C_C_R`: the camera's answer to a ``ConnectRequest``.
struct ConnectReply: Equatable, Sendable {
  /// The camera's verdict: zero for success.
  var responseCode: Int32

  /// The client id from the request.
  var clientID: Int32

  /// The camera's id for this connection, when it gave one.
  var deviceID: Int32?

  /// Creates a reply.
  init(responseCode: Int32, clientID: Int32, deviceID: Int32?) {
    self.responseCode = responseCode
    self.clientID = clientID
    self.deviceID = deviceID
  }

  /// Reads a reply from XML, or returns `nil` when the XML is some other message.
  init?(xml: String) {
    guard
      let root = XMLNode(parsing: xml), root.name == "P2P",
      let reply = root.child(named: "D2C_C_R"),
      let responseCode = reply.child(named: "rsp").flatMap({ Int32($0.text) }),
      let clientID = reply.child(named: "cid").flatMap({ Int32($0.text) })
    else { return nil }
    self.init(
      responseCode: responseCode,
      clientID: clientID,
      deviceID: reply.child(named: "did").flatMap { Int32($0.text) }
    )
  }
}

/// `C2D_DISC`: the client tells the camera it is closing the connection.
struct DisconnectRequest: Equatable, Sendable {
  /// The client's id for the connection.
  var clientID: Int32

  /// The camera's id for the connection.
  var deviceID: Int32

  /// The message as XML.
  var xml: String {
    """
    <P2P>
    <C2D_DISC>
    <cid>\(clientID)</cid>
    <did>\(deviceID)</did>
    </C2D_DISC>
    </P2P>

    """
  }
}

/// `C2D_HB`: the client tells the camera the connection is still wanted.
struct HeartbeatRequest: Equatable, Sendable {
  /// The client's id for the connection.
  var clientID: Int32

  /// The camera's id for the connection.
  var deviceID: Int32

  /// The message as XML.
  var xml: String {
    """
    <P2P>
    <C2D_HB>
    <cid>\(clientID)</cid>
    <did>\(deviceID)</did>
    </C2D_HB>
    </P2P>

    """
  }
}
