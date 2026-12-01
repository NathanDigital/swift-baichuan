import Baichuan
import Foundation
import Testing

/// The test camera's details, read from the git-ignored `camera.local.env` at the package root.
private enum LiveCamera {
  /// Whether the tests against the real camera were asked for.
  static let isRequested = ProcessInfo.processInfo.environment["BAICHUAN_LIVE_TESTS"] == "1"

  static func value(for key: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let contents = try String(
      contentsOf: root.appendingPathComponent("camera.local.env"), encoding: .utf8)
    for line in contents.split(whereSeparator: \.isNewline) {
      let parts = line.split(separator: "=", maxSplits: 1)
      if parts.count == 2, parts[0] == key {
        return parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t"))
      }
    }
    throw CocoaError(.keyValueValidation)
  }
}

/// Tests that wake the real camera; run them with `BAICHUAN_LIVE_TESTS=1 swift test --filter LiveCameraTests`.
@Suite(
  .enabled(if: LiveCamera.isRequested, "Set BAICHUAN_LIVE_TESTS=1 to run against the camera"),
  .serialized)
struct LiveCameraTests {
  @Test func performsTheDiscoveryHandshake() async throws {
    let host = try LiveCamera.value(for: "BAICHUAN_HOST")
    let uid = try LiveCamera.value(for: "BAICHUAN_UID")
    let camera = try await LocalDiscovery().performHandshake(withCameraUID: uid)
    #expect(camera.host == host)
    #expect(camera.port > 0)
  }

  @Test func readsBatteryAndDeviceInfoOverOneConnection() async throws {
    let camera = Camera(
      uid: try LiveCamera.value(for: "BAICHUAN_UID"),
      username: try LiveCamera.value(for: "BAICHUAN_USERNAME"),
      password: try LiveCamera.value(for: "BAICHUAN_PASSWORD")
    )
    let (info, battery, image) = try await camera.withConnection { connection in
      (
        connection.deviceInfo, try await connection.batteryStatus(),
        try await connection.captureStill(from: .sub)
      )
    }
    #expect(!info.type.isEmpty)
    #expect(info.resolution.width > 0)
    #expect(info.streams.count >= 1)
    #expect((0...100).contains(battery.percentage))
    #expect(!battery.chargeStatus.rawValue.isEmpty)
    #expect(image.bytes.starts(with: [0xff, 0xd8]))
    print(
      "live: \(info.type) \(info.resolution.width)x\(info.resolution.height);",
      "battery \(battery.percentage)% \(battery.chargeStatus.rawValue) on \(battery.powerSource.rawValue);",
      "sub-stream still \(image.bytes.count) bytes")
  }

  /// Fetches a still; set `BAICHUAN_LIVE_OUTPUT` to a file path to keep the image.
  @Test func capturesAStill() async throws {
    let camera = Camera(
      uid: try LiveCamera.value(for: "BAICHUAN_UID"),
      username: try LiveCamera.value(for: "BAICHUAN_USERNAME"),
      password: try LiveCamera.value(for: "BAICHUAN_PASSWORD")
    )
    let image = try await camera.captureStill()
    #expect(image.bytes.count > 10_000)
    #expect(image.bytes.starts(with: [0xff, 0xd8]))
    #expect(image.bytes.suffix(2) == [0xff, 0xd9])
    #expect(image.fileName.hasSuffix(".jpg"))
    if let path = ProcessInfo.processInfo.environment["BAICHUAN_LIVE_OUTPUT"] {
      try Data(image.bytes).write(to: URL(fileURLWithPath: path))
    }
  }
}
