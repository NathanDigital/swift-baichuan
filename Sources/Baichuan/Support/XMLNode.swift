/// An element of the small XML subset the camera uses: elements and text, with attributes ignored.
struct XMLNode: Equatable, Sendable {
  /// The deepest nesting of elements that is accepted.
  static let maximumDepth = 32

  /// The element's tag name.
  var name: String

  /// The element's own text, unescaped and with surrounding whitespace removed.
  var text: String

  /// The element's child elements, in document order.
  var children: [XMLNode]

  /// Creates an element.
  init(name: String, text: String = "", children: [XMLNode] = []) {
    self.name = name
    self.text = text
    self.children = children
  }

  /// Parses a document with a single root element, or returns `nil` when it is malformed.
  init?(parsing document: String) {
    let bytes = Array(document.utf8)
    let lessThan = UInt8(ascii: "<")
    let greaterThan = UInt8(ascii: ">")
    let slash = UInt8(ascii: "/")
    var position = 0
    var open: [XMLNode] = []
    var root: XMLNode?

    /// Closes `node`, attaching it to its parent or making it the root.
    func close(_ node: XMLNode) -> Bool {
      var node = node
      node.text = Self.unescape(Self.trim(node.text))
      if open.isEmpty {
        guard root == nil else { return false }
        root = node
      } else {
        open[open.count - 1].children.append(node)
      }
      return true
    }

    while position < bytes.count {
      guard bytes[position] == lessThan else {
        let end = bytes[position...].firstIndex(of: lessThan) ?? bytes.count
        let text = String(decoding: bytes[position..<end], as: UTF8.self)
        if open.isEmpty {
          guard text.allSatisfy(\.isWhitespace) else { return nil }
        } else {
          open[open.count - 1].text += text
        }
        position = end
        continue
      }
      if bytes[position...].starts(with: Array("<?".utf8)) {
        guard let end = Self.firstIndex(of: Array("?>".utf8), in: bytes, from: position) else {
          return nil
        }
        position = end + 2
        continue
      }
      if bytes[position...].starts(with: Array("<!--".utf8)) {
        guard let end = Self.firstIndex(of: Array("-->".utf8), in: bytes, from: position) else {
          return nil
        }
        position = end + 3
        continue
      }
      guard let end = bytes[position...].firstIndex(of: greaterThan) else { return nil }
      var tag = bytes[(position + 1)..<end]
      position = end + 1
      if tag.first == slash {
        let name = Self.trim(String(decoding: tag.dropFirst(), as: UTF8.self))
        guard let node = open.popLast(), node.name == name, close(node) else { return nil }
      } else {
        let isSelfClosing = tag.last == slash
        if isSelfClosing { tag = tag.dropLast() }
        let name = String(decoding: tag.prefix { !Self.isWhitespace($0) }, as: UTF8.self)
        guard !name.isEmpty, root == nil else { return nil }
        let node = XMLNode(name: name)
        if isSelfClosing {
          guard close(node) else { return nil }
        } else {
          guard open.count < Self.maximumDepth else { return nil }
          open.append(node)
        }
      }
    }
    guard open.isEmpty, let root else { return nil }
    self = root
  }

  /// Returns the first child element called `name`.
  func child(named name: String) -> XMLNode? {
    children.first { $0.name == name }
  }

  /// The element as XML, one tag to a line as the camera writes it; attributes are not kept.
  var serialized: String {
    guard !children.isEmpty else { return "<\(name)>\(Self.escape(text))</\(name)>\n" }
    return "<\(name)>\n" + children.map(\.serialized).joined() + "</\(name)>\n"
  }

  /// Returns `text` with the characters that XML reserves replaced by entities.
  static func escape(_ text: String) -> String {
    text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
  }

  private static func unescape(_ text: String) -> String {
    guard text.contains("&") else { return text }
    return text.replacing("&lt;", with: "<").replacing("&gt;", with: ">")
      .replacing("&quot;", with: "\"").replacing("&apos;", with: "'")
      .replacing("&amp;", with: "&")
  }

  private static func trim(_ text: String) -> String {
    var trimmed = text.drop(while: \.isWhitespace)
    while trimmed.last?.isWhitespace == true { trimmed.removeLast() }
    return String(trimmed)
  }

  private static func isWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d
  }

  private static func firstIndex(of pattern: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
    guard bytes.count - start >= pattern.count else { return nil }
    return (start...(bytes.count - pattern.count)).first { bytes[$0...].starts(with: pattern) }
  }
}
