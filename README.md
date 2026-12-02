# swift-baichuan

[![CI](https://github.com/NathanDigital/swift-baichuan/actions/workflows/ci.yml/badge.svg)](https://github.com/NathanDigital/swift-baichuan/actions/workflows/ci.yml)

A Swift library for talking to Reolink cameras over Baichuan, the protocol the Reolink app uses.

It wakes a battery-powered camera on the local network, logs in, and can then:

- fetch a still image
- stream live video and audio
- read the battery state and a few details of the device
- read and switch the infrared lights and the floodlight

Reolink publishes no specification for this protocol. The library was written by observing one
camera, with a head start from the protocol notes of other open-source projects.

## Status

This is early, experimental software.

- **Tested against one camera:** a Reolink Argus Eco Ultra, firmware `v3.0.0.4643_25042715`. Other
  models may behave differently or not work at all.
- **Tested with a camera on macOS only.** On Linux (Ubuntu 26.04, arm64) the package builds and
  its offline tests pass, but it has not yet been run against a camera there.
- **Local network only.** The camera is found by broadcast, so it must be on the same network
  segment as the caller. From inside a container that is expected to need host networking, which
  has not been tested. Connecting through Reolink's servers is not implemented.
- **Battery cameras over UDP only.** Mains-powered cameras and recorders that speak the protocol
  over TCP are not supported.
- **Version 0.x.** The API may change between minor versions until 1.0.

This project is not affiliated with or endorsed by Reolink. Use it at your own risk: it sends a
camera messages its maker never documented.

## Requirements

- Swift 6.4
- macOS 26 or Linux

## Adding it to a package

```swift
dependencies: [
  .package(url: "https://github.com/NathanDigital/swift-baichuan.git", .upToNextMinor(from: "0.1.1"))
],
targets: [
  .target(name: "MyTarget", dependencies: [.product(name: "Baichuan", package: "swift-baichuan")])
]
```

Minor versions may break the API before 1.0, so the example stays within one. Use `exact:` to pin
a single release.

## Usage

You need two things from the camera:

- **Its UID,** shown in the Reolink app under Device Info.
- **Its device password,** the one set on the camera itself when it was added to the app. This is
  not a Reolink account password.

```swift
import Baichuan

let camera = Camera(uid: "THE-CAMERA-UID", username: "admin", password: "the-device-password")
let image = try await camera.captureStill()
// image.bytes is a JPEG file; image.fileName is the camera's name for it.
```

A sleeping camera takes about 2 seconds to wake and answer, so the first call is the slowest.

### Doing several things in one connection

Every connection wakes a battery camera, so one connection costs less power than several.

```swift
let (image, battery, info) = try await camera.withConnection { connection in
  let battery = try await connection.batteryStatus()
  let image = try await connection.captureStill(from: .sub)
  return (image, battery, connection.deviceInfo)
}
print("\(info.type): battery at \(battery.percentage)%, \(battery.chargeStatus.rawValue)")
```

- `captureStill(from: .sub)` takes the image from the low-resolution stream.
- `camera.captureStill()`, `camera.batteryStatus()` and `camera.deviceInfo()` each do one thing
  over a connection of their own.
- A connection runs one operation at a time and cannot be shared between tasks.
- Timeouts and the broadcast addresses are set through `camera.discovery` and
  `camera.operationTimeout`.

### Live video

```swift
try await camera.withVideoStream(from: .sub) { packets in
  for try await packet in packets {
    switch packet {
    case .info(let info):
      print("\(info.resolution.width)x\(info.resolution.height) at \(info.frameRate) fps")
    case .video(let frame):
      try forward(frame.data)  // H.264 or H.265, Annex B
    case .audio(let audio):
      break  // AAC with ADTS headers
    }
  }
}
```

The stream runs until the closure returns or the task is cancelled; either way the library stops
the stream and disconnects. `connection.withVideoStream` does the same on a connection you
already have.

What you get, and what forwarding it to a browser needs:

- **Encoded frames, not pictures.** `frame.data` is one frame in Annex B form, ready to write to
  a decoder, a muxer or a media server unchanged. This library does not decode, mux or serve.
- **Codec per stream.** On the tested camera `.sub` is H.264 at 896 by 512 and `.main` is H.265
  at 3840 by 2160, both at 15 frames a second with a key frame every two seconds. Every browser
  plays H.264; H.265 support varies, so prefer `.sub` for browsers.
- **Joining viewers.** `frame.isKeyFrame` marks frames that carry the decoder's parameter sets. A
  new viewer must start at one, so keep the latest key frame and what followed it if viewers
  join mid-stream.
- **Timing.** `frame.timestamp` increases steadily and suits presentation times; `captureTime`,
  on key frames, is the time of day.
- **Read promptly.** The camera does not slow down for a slow reader. Falling far behind fails
  with `CameraError.bufferOverflow`, so hand frames to another task or drop them if the next
  stage stalls.
- **Battery.** A stream keeps the camera awake. Start it when a viewer arrives and end it when
  the last one leaves.

### Lights

```swift
try await camera.withConnection { connection in
  let lights = try await connection.ledState()
  print("infrared: \(lights.infraredMode.rawValue)")
  try await connection.setInfraredMode(.off)  // or .on, .auto

  if try await connection.isFloodlightOn() == false {
    try await connection.setFloodlight(on: true)
  }
}
```

- **Infrared mode is a stored setting.** It stays as set after the connection ends, so put it
  back if the change was meant to be temporary.
- **The floodlight is tied to the connection.** The camera was found with it off again after a
  disconnect, so keep the connection open for as long as the light should stay on.
- `setFloodlight(on:)` returns once the camera reports the light in the new state, which takes
  a second or two.
- On a camera without a floodlight, `isFloodlightOn()` fails with `CameraError.timedOut`.

### Errors

- `DiscoveryError.timedOut`: no camera with that UID answered within `camera.discovery.timeout`
  (30 seconds by default).
- `CameraError.loginRejected(remainingAttempts:)`: the user name or password is wrong.
- Other `CameraError` cases cover a camera that stops answering, refuses a request or sends
  something unreadable.

`LocalDiscovery().performHandshake(withCameraUID:)` performs only the first step, which is a way
to check that a camera is reachable without logging in.

## Failed logins are counted

The camera counts wrong passwords and reports how many attempts remain. Its settings suggest it
locks logins for a time after ten failures.

- The library never retries a rejected login.
- Do not retry in your own code with credentials that have just been rejected.

## Development

```sh
swift build
swift test
swift format lint -s -r Sources Tests Package.swift
```

- The tests need no camera. They run against captured packet headers and a fake camera that
  answers as the real one was seen to.
- Tests against a real camera are skipped unless `BAICHUAN_LIVE_TESTS=1` is set. They read the
  camera's details from a git-ignored `camera.local.env` at the package root, with the keys
  `BAICHUAN_HOST` (the camera's IP address), `BAICHUAN_UID`, `BAICHUAN_USERNAME` and
  `BAICHUAN_PASSWORD`. They wake the camera, switch its
  floodlight on and off, and change its infrared setting and put it back.
- [`docs/protocol.md`](docs/protocol.md) records what is known about the protocol and marks what
  has been verified against the camera.
- `CLAUDE.md` holds the project's working rules. The toolchain is pinned to Swift 6.4.2 through
  `.swift-version`.

Never commit a camera's UID, password, or a capture of its traffic. Encrypted traffic together
with the login exchange is enough to guess a password offline.

## Acknowledgements

The starting map of the protocol came from the published notes and field names of
[neolink](https://github.com/QuantumEntangledAndy/neolink) and its forks, and one message id from
[reolink_aio](https://github.com/starkillerOG/reolink_aio). This library contains no code from
either; everything in it was written from scratch and checked against a camera.

## Licence

Apache License 2.0. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).
