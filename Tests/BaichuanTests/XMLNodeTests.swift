import Testing

@testable import Baichuan

@Suite struct XMLNodeTests {
  @Test func parsesTheCapturedConnectReply() throws {
    let root = try #require(XMLNode(parsing: Captures.connectReplyXML))
    #expect(root.name == "P2P")
    let reply = try #require(root.child(named: "D2C_C_R"))
    #expect(reply.children.map(\.name) == ["timer", "rsp", "cid", "did"])
    #expect(reply.child(named: "timer")?.child(named: "hbt")?.text == "60000")
    #expect(reply.child(named: "did")?.text == "416")
    #expect(reply.text.isEmpty)
  }

  @Test func skipsDeclarationsCommentsAndAttributes() throws {
    let document = """
      <?xml version="1.0" encoding="UTF-8" ?>
      <!-- a comment -->
      <body><Snap version="1.1"><time> 0 </time><empty/></Snap></body>
      """
    let root = try #require(XMLNode(parsing: document))
    let snap = try #require(root.child(named: "Snap"))
    #expect(snap.child(named: "time")?.text == "0")
    #expect(snap.child(named: "empty") == XMLNode(name: "empty"))
  }

  @Test func unescapesEntitiesThatEscapeProduces() throws {
    let text = "a<b>&c"
    #expect(XMLNode.escape(text) == "a&lt;b&gt;&amp;c")
    let root = try #require(XMLNode(parsing: "<t>\(XMLNode.escape(text))</t>"))
    #expect(root.text == text)
    #expect(XMLNode(parsing: "<t>&amp;lt;</t>")?.text == "&lt;")
  }

  @Test(arguments: [
    "", "   ", "text", "<a>", "<a></b>", "</a>", "<a><b></a></b>", "<a></a><b></b>",
    "<a></a>trailing",
    "<a", "<>x</>", "<?xml", "<!-- <a></a>", "<a/><a/>",
  ])
  func rejectsMalformedDocuments(document: String) {
    #expect(XMLNode(parsing: document) == nil)
  }

  @Test func serializesOneTagToALine() {
    let node = XMLNode(
      name: "LedState",
      children: [
        XMLNode(name: "state", text: "a<b"),
        XMLNode(name: "schedule", children: [XMLNode(name: "startHour", text: "18")]),
        XMLNode(name: "empty"),
      ])
    let expected = """
      <LedState>
      <state>a&lt;b</state>
      <schedule>
      <startHour>18</startHour>
      </schedule>
      <empty></empty>
      </LedState>

      """
    #expect(node.serialized == expected)
    #expect(XMLNode(parsing: node.serialized) == node)
  }

  @Test func boundsNesting() {
    func nested(_ depth: Int) -> String {
      String(repeating: "<a>", count: depth) + String(repeating: "</a>", count: depth)
    }
    #expect(XMLNode(parsing: nested(XMLNode.maximumDepth)) != nil)
    #expect(XMLNode(parsing: nested(XMLNode.maximumDepth + 1)) == nil)
  }

  @Test func survivesArbitraryText() {
    let alphabet = Array("<>/?!-&;a \n")
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<2000 {
      let document = String(
        (0..<Int.random(in: 0...40, using: &generator)).map { _ in
          alphabet.randomElement(using: &generator) ?? "a"
        })
      // Parsing either succeeds or returns nil; this test fails only by trapping.
      _ = XMLNode(parsing: document)
    }
  }
}
