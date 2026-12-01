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

  /// Switches the floodlight on and off, and the infrared lights off and back to how they were.
  @Test func readsAndSwitchesTheLights() async throws {
    let camera = Camera(
      uid: try LiveCamera.value(for: "BAICHUAN_UID"),
      username: try LiveCamera.value(for: "BAICHUAN_USERNAME"),
      password: try LiveCamera.value(for: "BAICHUAN_PASSWORD")
    )
    try await camera.withConnection { connection in
      let original = try await connection.ledState()
      let changed: LEDState.InfraredMode = original.infraredMode == .off ? .auto : .off
      let result: Result<LEDState, any Error>
      do {
        try await connection.setInfraredMode(changed)
        result = .success(try await connection.ledState())
      } catch {
        result = .failure(error)
      }
      // Put the camera's setting back whatever happened.
      try await connection.setInfraredMode(original.infraredMode)
      let restored = try await connection.ledState()
      #expect(try result.get().infraredMode == changed)
      #expect(try result.get().infraredBrightness == original.infraredBrightness)
      #expect(try result.get().isStatusLightOn == original.isStatusLightOn)
      #expect(restored == original)

      let wasOn = try await connection.isFloodlightOn()
      try await connection.setFloodlight(on: true)
      let isOn = try await connection.isFloodlightOn()
      try await connection.setFloodlight(on: false)
      let isOff = try await connection.isFloodlightOn() == false
      #expect(isOn)
      #expect(isOff)
      print(
        "live lights: infrared \(original.infraredMode.rawValue) brightness \(original.infraredBrightness ?? -1),",
        "status light \(original.isStatusLightOn ? "on" : "off"), floodlight was \(wasOn ? "on" : "off")"
      )
    }
  }

  /// Streams for a few seconds; set `BAICHUAN_LIVE_OUTPUT` to a directory to keep the video.
  @Test(arguments: [VideoStream.sub, .main])
  func streamsVideo(stream: VideoStream) async throws {
    let camera = Camera(
      uid: try LiveCamera.value(for: "BAICHUAN_UID"),
      username: try LiveCamera.value(for: "BAICHUAN_USERNAME"),
      password: try LiveCamera.value(for: "BAICHUAN_PASSWORD")
    )
    let packets = try await camera.withVideoStream(from: stream) { packets in
      var collected: [MediaPacket] = []
      var frameCount = 0
      for try await packet in packets {
        collected.append(packet)
        if case .video = packet { frameCount += 1 }
        if frameCount == 45 { break }
      }
      return collected
    }
    let frames = packets.compactMap { packet in
      if case .video(let frame) = packet { frame } else { nil }
    }
    let audioCount = packets.count { if case .audio = $0 { true } else { false } }
    guard case .info(let info)? = packets.first else {
      Issue.record("the stream did not start with an info packet")
      return
    }
    let first = try #require(frames.first)
    #expect(info.resolution.width > 0)
    #expect(first.isKeyFrame)
    #expect(first.captureTime != nil)
    #expect(first.data.starts(with: [0, 0, 0, 1]))
    #expect(frames.count == 45)
    #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
    let span = try #require(frames.last).timestamp - first.timestamp
    print(
      "live \(stream): \(info.resolution.width)x\(info.resolution.height) at \(info.frameRate) fps,",
      "\(first.codec), \(frames.count) frames over \(span),",
      "key frames \(frames.count { $0.isKeyFrame }), audio packets \(audioCount),",
      "\(frames.reduce(0) { $0 + $1.data.count }) video bytes")
    if let directory = ProcessInfo.processInfo.environment["BAICHUAN_LIVE_OUTPUT"] {
      let name = "live-\(stream).\(first.codec == .h264 ? "h264" : "h265")"
      try Data(frames.flatMap(\.data)).write(
        to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }
  }

  /// Fetches a still; set `BAICHUAN_LIVE_OUTPUT` to a directory to keep the image.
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
    if let directory = ProcessInfo.processInfo.environment["BAICHUAN_LIVE_OUTPUT"] {
      try Data(image.bytes).write(
        to: URL(fileURLWithPath: directory).appendingPathComponent("live-still.jpg"))
    }
  }
}
