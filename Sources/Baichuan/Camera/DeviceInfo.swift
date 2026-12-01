/// What a camera says about itself when a user logs in.
public struct DeviceInfo: Equatable, Sendable {
  /// The camera's device type, such as `wifi_solo_ipc`.
  public var type: String

  /// The camera's broad category, such as `IPC`.
  public var category: String

  /// How many video channels the device has; one for a standalone camera.
  public var channelCount: Int

  /// Whether the camera reports an SD card.
  public var hasSDCard: Bool

  /// The camera's full resolution.
  public var resolution: Resolution

  /// The video streams the camera offers.
  public var streams: [StreamDescription]

  /// Creates a description of a camera.
  public init(
    type: String,
    category: String,
    channelCount: Int,
    hasSDCard: Bool,
    resolution: Resolution,
    streams: [StreamDescription]
  ) {
    self.type = type
    self.category = category
    self.channelCount = channelCount
    self.hasSDCard = hasSDCard
    self.resolution = resolution
    self.streams = streams
  }

  /// Reads the description from the body of a successful login reply, or returns `nil` when the
  /// body holds no `DeviceInfo`.
  init?(loginReply body: XMLNode) {
    guard let info = body.child(named: "DeviceInfo") else { return nil }
    let tables = body.child(named: "StreamInfoList")?.children.flatMap { streamInfo in
      streamInfo.children.filter { $0.name == "encodeTable" }
    }
    self.init(
      type: info.child(named: "type")?.text ?? "",
      category: info.child(named: "typeInfo")?.text ?? "",
      channelCount: info.child(named: "channelNum").flatMap { Int($0.text) } ?? 0,
      hasSDCard: info.child(named: "sdCard")?.text == "1",
      resolution: Resolution(info.child(named: "resolution")),
      streams: (tables ?? []).map { table in
        StreamDescription(
          name: table.child(named: "type")?.text ?? "",
          resolution: Resolution(table.child(named: "resolution")),
          defaultFrameRate: table.child(named: "defaultFramerate").flatMap { Int($0.text) } ?? 0,
          defaultBitRate: table.child(named: "defaultBitrate").flatMap { Int($0.text) } ?? 0
        )
      }
    )
  }
}

/// The size of an image or video frame in pixels.
public struct Resolution: Equatable, Sendable {
  /// The width in pixels.
  public var width: Int

  /// The height in pixels.
  public var height: Int

  /// Creates a resolution.
  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }

  /// Reads a resolution from an element with `width` and `height` children; missing values are zero.
  init(_ node: XMLNode?) {
    self.init(
      width: node?.child(named: "width").flatMap { Int($0.text) } ?? 0,
      height: node?.child(named: "height").flatMap { Int($0.text) } ?? 0
    )
  }
}

/// One of the video streams a camera offers, as the camera describes it.
public struct StreamDescription: Equatable, Sendable {
  /// The camera's name for the stream, such as `mainStream` or `subStream`.
  public var name: String

  /// The stream's frame size.
  public var resolution: Resolution

  /// The stream's default frame rate, in frames per second.
  public var defaultFrameRate: Int

  /// The stream's default bit rate, as the camera reports it; it appears to be in kilobits per second.
  public var defaultBitRate: Int

  /// Creates a description of a stream.
  public init(name: String, resolution: Resolution, defaultFrameRate: Int, defaultBitRate: Int) {
    self.name = name
    self.resolution = resolution
    self.defaultFrameRate = defaultFrameRate
    self.defaultBitRate = defaultBitRate
  }
}
