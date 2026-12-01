# swift-baichuan

A Swift library for Baichuan, the protocol that Reolink cameras and the Reolink app speak.

It is at an early stage. So far it can fetch one still image from a battery-powered camera on the
local network, which involves waking the camera, logging in and downloading a JPEG. It has been
tested against one camera model, an Argus Eco Ultra.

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

- The UID is shown in the Reolink app under Device Info. The password is the one set on the camera
  itself, not a Reolink account password.
- The camera is found by broadcasting on the local network, so it must be on the same network
  segment as the caller. A sleeping camera can take ten seconds or more to answer.
- `captureStill(from: .sub)` takes the image from the low-resolution stream.
- Timeouts and the broadcast addresses are set through `camera.discovery` and
  `camera.operationTimeout`.

### Errors

- `DiscoveryError.timedOut`: no camera with that UID answered.
- `CameraError.loginRejected(remainingAttempts:)`: the user name or password is wrong. The camera
  counts failed logins and reports how many remain, so do not retry with the same credentials.
- Other `CameraError` cases cover a camera that stops answering, refuses the request or sends
  something unreadable.

`LocalDiscovery().performHandshake(withCameraUID:)` performs only the first step, which is a way to
check that a camera is reachable without logging in.

## Development

See `CLAUDE.md` for the build, test and lint commands, and `docs/protocol.md` for what is known
about the protocol.
