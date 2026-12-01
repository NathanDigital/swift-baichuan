/// The state of a camera's battery.
public struct BatteryStatus: Equatable, Sendable {
  /// How a battery is charging.
  public struct ChargeStatus: RawRepresentable, Hashable, Sendable {
    /// The camera's word for the state.
    public var rawValue: String

    /// Creates a state from the camera's word for it.
    public init(rawValue: String) {
      self.rawValue = rawValue
    }

    /// The battery is charging.
    public static let charging = ChargeStatus(rawValue: "charging")

    /// The battery is full and on external power.
    public static let chargeComplete = ChargeStatus(rawValue: "chargeComplete")

    /// The battery is not charging.
    public static let notCharging = ChargeStatus(rawValue: "none")
  }

  /// What is powering a camera besides its battery.
  public struct PowerSource: RawRepresentable, Hashable, Sendable {
    /// The camera's word for the source.
    public var rawValue: String

    /// Creates a source from the camera's word for it.
    public init(rawValue: String) {
      self.rawValue = rawValue
    }

    /// A mains adapter.
    public static let adapter = PowerSource(rawValue: "adapter")

    /// A solar panel.
    public static let solarPanel = PowerSource(rawValue: "solarPanel")
  }

  /// The charge, from 0 to 100.
  public var percentage: Int

  /// How the battery is charging.
  public var chargeStatus: ChargeStatus

  /// What the camera says is powering it besides the battery.
  public var powerSource: PowerSource

  /// The battery voltage as the camera reports it; it appears to be in millivolts.
  public var voltage: Int

  /// The battery current as the camera reports it; its unit is not established.
  public var current: Int

  /// The battery temperature as the camera reports it; it appears to be in degrees Celsius.
  public var temperature: Int

  /// Whether the camera says the battery is low.
  public var isLowPower: Bool

  /// Creates a battery state.
  public init(
    percentage: Int,
    chargeStatus: ChargeStatus,
    powerSource: PowerSource,
    voltage: Int,
    current: Int,
    temperature: Int,
    isLowPower: Bool
  ) {
    self.percentage = percentage
    self.chargeStatus = chargeStatus
    self.powerSource = powerSource
    self.voltage = voltage
    self.current = current
    self.temperature = temperature
    self.isLowPower = isLowPower
  }

  /// Reads the state from a `BatteryInfo` element, or returns `nil` when it has no percentage.
  init?(_ info: XMLNode) {
    guard let percentage = info.child(named: "batteryPercent").flatMap({ Int($0.text) }) else {
      return nil
    }
    self.init(
      percentage: percentage,
      chargeStatus: ChargeStatus(rawValue: info.child(named: "chargeStatus")?.text ?? ""),
      powerSource: PowerSource(rawValue: info.child(named: "adapterStatus")?.text ?? ""),
      voltage: info.child(named: "voltage").flatMap { Int($0.text) } ?? 0,
      current: info.child(named: "current").flatMap { Int($0.text) } ?? 0,
      temperature: info.child(named: "temperature").flatMap { Int($0.text) } ?? 0,
      isLowPower: info.child(named: "lowPower")?.text == "1"
    )
  }
}
