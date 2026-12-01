@testable import Baichuan

/// Datagrams captured from the test camera (Argus Eco Ultra, firmware v3.0.0.4643_25042715) on 2026-12-02.
///
/// Neither holds the camera's UID or address.
enum Captures {
  /// The camera's `D2C_C_R` answer to a `C2D_C` sent under transaction id 252.
  static let connectReply = bytes(
    fromHex: """
      3acf872a9500000001000000fc000000cb2d4ff57b6d1f4fb78a501e756c487b09364f881b6f56ebb18af8af8c8614e5\
      9fe7c2277701027bece652507b477506675441b2172710eeb6c6cc99d88005bd97e4c22777010277ebf452507b006351\
      3b0103bc2d274df5a4c6f6999f9002f39fdece742e59132eb0b4586d771926006f585ee14e7f018ce89cafc18ed640b5\
      9dfb967e23032723a6c45e19186c486a686e4dad77296fb8de
      """)

  /// The XML inside ``connectReply``.
  static let connectReplyXML = """
    <P2P>
    <D2C_C_R>
    <timer>
    <def>3000</def>
    <hb>10000</hb>
    <hbt>60000</hbt>
    </timer>
    <rsp>0</rsp>
    <cid>1944706189</cid>
    <did>416</did>
    </D2C_C_R>
    </P2P>

    """

  /// A `D2C_HB` heartbeat the camera sent under its own transaction id, 426.
  static let heartbeat = bytes(
    fromHex: """
      3acf872a4500000001000000aa010000d31ccadac96d1f4f098b501ec76c4870465b7bbeb6725bb8b3c0f29169d347b2\
      77ecce38965449213dbd08339111230932595ee6bc7f018cbed682971dbc39c171dfce38a50f7d213d
      """)

  /// The XML inside ``heartbeat``.
  static let heartbeatXML = """
    <P2P>
    <D2C_HB>
    <cid>1944706189</cid>
    <did>416</did>
    </D2C_HB>
    </P2P>

    """

  /// Returns the bytes that a string of hexadecimal digit pairs spells out.
  static func bytes(fromHex hex: String) -> [UInt8] {
    let digits = hex.compactMap(\.hexDigitValue)
    return stride(from: 0, to: digits.count - 1, by: 2).map {
      UInt8(digits[$0] << 4 | digits[$0 + 1])
    }
  }
}
