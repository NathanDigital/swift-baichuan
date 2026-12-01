/// The state of a camera's infrared lights and status light.
public struct LEDState: Equatable, Sendable {
  /// When a camera's infrared lights are on.
  public struct InfraredMode: RawRepresentable, Hashable, Sendable {
    /// The camera's word for the mode.
    public var rawValue: String

    /// Creates a mode from the camera's word for it.
    public init(rawValue: String) {
      self.rawValue = rawValue
    }

    /// The camera turns the infrared lights on when it is dark.
    public static let auto = InfraredMode(rawValue: "auto")

    /// The infrared lights stay on.
    public static let on = InfraredMode(rawValue: "open")

    /// The infrared lights stay off.
    public static let off = InfraredMode(rawValue: "close")
  }

  /// When the infrared lights are on.
  public var infraredMode: InfraredMode

  /// The brightness of the infrared lights from 0 to 100, when the camera reports it.
  public var infraredBrightness: Int?

  /// Whether the camera's status light is enabled.
  public var isStatusLightOn: Bool

  /// Creates a state.
  public init(infraredMode: InfraredMode, infraredBrightness: Int? = nil, isStatusLightOn: Bool) {
    self.infraredMode = infraredMode
    self.infraredBrightness = infraredBrightness
    self.isStatusLightOn = isStatusLightOn
  }

  /// Reads the state from a `LedState` element, or returns `nil` when it has no infrared mode.
  init?(_ state: XMLNode) {
    guard let mode = state.child(named: "state")?.text, !mode.isEmpty else { return nil }
    self.init(
      infraredMode: InfraredMode(rawValue: mode),
      infraredBrightness: state.child(named: "IRLedBrightness").flatMap { Int($0.text) },
      isStatusLightOn: state.child(named: "lightState")?.text == "open"
    )
  }
}
