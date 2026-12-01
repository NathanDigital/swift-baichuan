# swift-baichuan

A Swift library for Baichuan, the protocol that Reolink cameras and the Reolink app speak.

It is at an early stage. So far it can wake a battery-powered camera on the local network, log
in, and read a still image, live video and audio, the battery state and a few details of the
device, and read and switch the infrared lights and the floodlight. It has been tested against
one camera model, an Argus Eco Ultra.

## Requirements

- Swift 6.4
- macOS 26 or Linux

## Adding it to a package

```swift
dependencies: [
  .package(url: "<repository URL>", exact: "<release tag>")
],
targets: [
  .target(name: "MyTarget", dependencies: [.product(name: "Baichuan", package: "swift-baichuan")])
]
```

## Usage

```swift
import Baichuan

let camera = Camera(uid: "THE-CAMERA-UID", username: "admin", password: "the-device-password")
let image = try await camera.captureStill()
// image.bytes is a JPEG file; image.fileName is the camera's name for it.
```

To do several things while the camera is awake, use one connection. Every connection wakes a
battery camera, so one connection costs less power than several.

```swift
let (image, battery, info) = try await camera.withConnection { connection in
  let battery = try await connection.batteryStatus()
  let image = try await connection.captureStill(from: .sub)
  return (image, battery, connection.deviceInfo)
}
print("\(info.type): battery at \(battery.percentage)%, \(battery.chargeStatus.rawValue)")
```

`camera.batteryStatus()` and `camera.deviceInfo()` each do one thing over a connection of their
own, as `camera.captureStill()` does.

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

- The UID is shown in the Reolink app under Device Info. The password is the one set on the camera
  itself, not a Reolink account password.
- The camera is found by broadcasting on the local network, so it must be on the same network
  segment as the caller. A sleeping camera can take 20 seconds to answer.
- `captureStill(from: .sub)` takes the image from the low-resolution stream.
- Timeouts and the broadcast addresses are set through `camera.discovery` and
  `camera.operationTimeout`.

### Errors

- `DiscoveryError.timedOut`: no camera with that UID answered within `camera.discovery.timeout`
  (30 seconds by default; a sleeping camera can take 20).
- `CameraError.loginRejected(remainingAttempts:)`: the user name or password is wrong. The camera
  counts failed logins and reports how many remain, so do not retry with the same credentials.
- Other `CameraError` cases cover a camera that stops answering, refuses the request or sends
  something unreadable.

`LocalDiscovery().performHandshake(withCameraUID:)` performs only the first step, which is a way to
check that a camera is reachable without logging in.

## Development

See `CLAUDE.md` for the build, test and lint commands, and `docs/protocol.md` for what is known
about the protocol.
