import Testing

@testable import Baichuan

@Suite struct DiscoveryMessagesTests {
  @Test func connectRequestCarriesItsFields() throws {
    let request = ConnectRequest(uid: "EXAMPLEUID0000", clientPort: 53555, clientID: -42)
    let root = try #require(XMLNode(parsing: request.xml))
    #expect(root.name == "P2P")
    #expect(root.children.map(\.name) == ["C2D_C"])
    let connect = try #require(root.child(named: "C2D_C"))
    #expect(connect.child(named: "uid")?.text == "EXAMPLEUID0000")
    #expect(connect.child(named: "cli")?.child(named: "port")?.text == "53555")
    #expect(connect.child(named: "cid")?.text == "-42")
    #expect(connect.child(named: "mtu")?.text == "1350")
    #expect(connect.child(named: "debug")?.text == "0")
    #expect(connect.child(named: "p")?.text == "MAC")
  }

  @Test func connectRequestEscapesTheUID() throws {
    let request = ConnectRequest(uid: "</uid><x>&", clientPort: 1, clientID: 1)
    let connect = try #require(XMLNode(parsing: request.xml)?.child(named: "C2D_C"))
    #expect(connect.child(named: "uid")?.text == "</uid><x>&")
    #expect(connect.child(named: "x") == nil)
  }

  @Test func readsTheCapturedConnectReply() {
    #expect(
      ConnectReply(xml: Captures.connectReplyXML)
        == ConnectReply(responseCode: 0, clientID: 1_944_706_189, deviceID: 416))
  }

  @Test func readsARefusalWithoutADeviceID() {
    let xml = "<P2P><D2C_C_R><rsp>-3</rsp><cid>7</cid></D2C_C_R></P2P>"
    #expect(ConnectReply(xml: xml) == ConnectReply(responseCode: -3, clientID: 7, deviceID: nil))
  }

  @Test(arguments: [
    Captures.heartbeatXML,
    "<P2P><D2C_C_R><cid>7</cid><did>1</did></D2C_C_R></P2P>",
    "<P2P><D2C_C_R><rsp>0</rsp><cid>99999999999</cid></D2C_C_R></P2P>",
    "<D2C_C_R><rsp>0</rsp><cid>7</cid></D2C_C_R>",
    "not xml",
  ])
  func doesNotReadAnythingElseAsAConnectReply(xml: String) {
    #expect(ConnectReply(xml: xml) == nil)
  }

  @Test func disconnectRequestCarriesBothIDs() throws {
    let root = try #require(XMLNode(parsing: DisconnectRequest(clientID: 5, deviceID: 416).xml))
    let disconnect = try #require(root.child(named: "C2D_DISC"))
    #expect(disconnect.child(named: "cid")?.text == "5")
    #expect(disconnect.child(named: "did")?.text == "416")
  }
}
