# swift-baichuan

A Swift library for Baichuan, the protocol that Reolink cameras and the Reolink app speak.

It is at an early stage. So far it can perform the discovery handshake with a camera on the local
network, which is the first step of a connection to a battery-powered camera. Logging in and
fetching an image are not implemented yet.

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

let camera = try await LocalDiscovery().performHandshake(withCameraUID: "THE-CAMERA-UID")
print("camera answered from \(camera.host):\(camera.port)")
```

The camera is found by its UID, which the Reolink app shows under Device Info. The request is
broadcast on the local network, so the camera must be on the same network segment as the caller.
A sleeping battery camera can take ten seconds or more to answer; the default timeout is 15
seconds and can be changed through `LocalDiscovery.Configuration`.

`performHandshake` throws `DiscoveryError.timedOut` when no camera answers and
`DiscoveryError.refused` when the camera answers with a failure code.

## Development

See `CLAUDE.md` for the build, test and lint commands, and `docs/protocol.md` for what is known
about the protocol.
