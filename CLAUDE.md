# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

- `swift-baichuan`: a pure-Swift library for Baichuan, the proprietary protocol that Reolink cameras and the Reolink app speak.
- Package name `swift-baichuan`; library product and module `Baichuan`.
- Reolink publishes no specification; "Baichuan" is the community's name for the protocol, from the vendor's own internal naming.
- First goal: fetch one still image from a battery-powered Reolink Argus Eco Ultra on the local network.
- The test camera is on the local network, at the host in `camera.local.env`; the protocol is worked out by reverse engineering against it.
- All code in this package is Swift: no C, C++ or assembly targets.
- Prefer Swift libraries for dependencies; a C library is allowed when no suitable Swift one exists.
- Its first user is a downstream service that pins it by release tag with `exact:`.
- Written from scratch: never copy or port code from `neolink` (AGPL-3.0) or any other project into this repository.
- `docs/protocol.md` records what `neolink` and its forks know about the protocol; all of it is unverified until checked against the camera.
- Implemented so far: the discovery handshake (`LocalDiscovery`), and over a logged-in BcUDP connection (`Camera.withConnection`) a still, the battery state, the login reply's device details, live video (`withVideoStream`), and reading and switching the infrared lights and the floodlight; no design is decided beyond what exists and what this file says.
- Reading and setting the clock was built and removed as not needed; `docs/protocol.md` keeps what was learned (messages 104 to 106).
- The library delivers encoded frames (H.264 or H.265 in Annex B, AAC with ADTS); decoding, muxing and serving browsers are the caller's job.
- The camera counts failed logins (`remainTimes`): never retry a rejected login, and never run a live test with credentials that might be wrong.
- Develop on the Mac, because only the host can broadcast to the camera; the Linux container builds the package and runs the offline tests but cannot reach the camera.
- The release target is Linux arm64: never use an API, framework or dependency that is unavailable on Linux.
- Single-developer project: commit everything straight to `main`; no feature branches or pull requests.
- Public repository: `github.com/NathanDigital/swift-baichuan`, Apache-2.0; `LICENSE` is the unmodified licence text and the copyright line is in `NOTICE`.
- Everything committed is public: no private names, addresses, hosts or details of other projects beyond what is already here.
- Keep this file short: one single-line directive per line, and update it when the structure or a rule changes.

## Commands

- Build: `swift build`
- Test: `swift test`
- One test: append `--filter <SuiteOrTestName>` to the test command.
- Lint: `swift format lint -s -r Sources Tests Package.swift`; fix formatting with `swift format -i -r Sources Tests Package.swift`.
- Live tests against the camera: `BAICHUAN_LIVE_TESTS=1 swift test --filter LiveCameraTests`; they wake it, so they are skipped otherwise.
- Use the `swift` command line on the Mac, not an Xcode project or scheme.
- Linux image: `docker build -t swift-baichuan-build:swift-6.4.2 docker`
- Linux build: `docker run --rm -v "$PWD":/src -w /src swift-baichuan-build:swift-6.4.2 swift build --build-tests --scratch-path .build-linux`
- Linux test and lint: the same command with `swift test --scratch-path .build-linux` or the lint command in place of the build.
- The Mac builds into `.build` and the container into `.build-linux`; never point both at one directory.
- Run the Linux build and tests before tagging a release and after adding platform-specific code.
- CI (`.github/workflows/ci.yml`) builds, tests and lints on Linux arm64 in the `docker/` image on every push to `main` and every pull request; it never runs live camera tests and holds no secrets.
- Pin every GitHub Action to a commit SHA with its version in a comment.
- If the container stalls fetching dependencies, mount a copy of the Mac's `~/Library/Caches/org.swift.swiftpm` at `/root/.cache/org.swift.swiftpm`.
- Never hide a long command's progress behind an output filter; run it in the background with its output visible.

## Structure

- `Sources/Baichuan/Discovery`: discovery datagram codec, checksum, XML messages, handshake logic and the public `LocalDiscovery`.
- `Sources/Baichuan/Stream`: data and ack datagram codec, `ReliableStream` (the BcUDP reliability state machine, which does no I/O) and `StreamConnection` (keeps a connection alive).
- `Sources/Baichuan/Messages`: `BCMessage`, its stream parser, and `BCCipher` (XOR and AES).
- `Sources/Baichuan/Camera`: `CameraSession` (login and request logic), the public `Camera` and `Camera.Connection`, and the public value types they return.
- Anything that must reach the camera when a task is cancelled (stopping a stream, disconnecting) runs in an unstructured `Task`, as `Camera.withConnection` does.
- The camera only pushes the floodlight's state (message 291); `CameraSession` keeps the latest pushes as they pass so a later question can be answered.
- A setting is changed by reading the camera's XML, changing one field and writing all of it back (`XMLNode.serialized`), so unknown fields survive.
- Never send a message id to the camera without knowing what it does: some ids act (23 reboots, 103 formats the SD card). Take ids from a source, never from a scan.
- The camera refuses some writes for about a second after login; when a write that works in a probe fails in the library, compare timing before content.
- Live tests that change a camera setting must put it back even when they fail.
- `Camera.Connection` is deliberately not `Sendable`: only one task may read the message stream, so operations on a connection run one at a time.
- `Sources/Baichuan/Media`: the public media packet types and `BcMediaParser`, which cuts the live stream's bytes into packets.
- `Sources/Baichuan/Transport`: `UDPSocket`, the only code that touches swift-nio.
- `Sources/Baichuan/Support`: byte helpers and `XMLNode`, a bounded parser for the XML subset the camera sends.
- Protocol logic takes bytes or messages in and out and never touches the socket, so it tests without a network; keep it that way.
- `Tests/BaichuanTests/Captures.swift` and the header fixtures in other tests are bytes captured from the camera; tests must keep matching them exactly.
- `Tests/BaichuanTests/MediaFixtures.swift` holds the camera's media packet headers with filler payloads; never commit real video or audio from the camera.
- `Tests/BaichuanTests/FakeCamera.swift` answers as the real camera was seen to; update it when the camera is seen to behave differently.
- Never commit a capture of encrypted traffic, a nonce or a credential hash: with them the password can be guessed offline.
- Dependencies: swift-nio (`NIOCore`, `NIOPosix`) and swift-crypto (`Crypto`, `CryptoExtras`); Foundation is imported only where swift-crypto's API needs it and in tests.

## Toolchain

- Swift is pinned to 6.4.2 on both platforms: `.swift-version` for the Mac, `docker/Dockerfile` for Linux; change them together.
- On the Mac the toolchain comes from `swiftly`, which reads `.swift-version`; `.envrc` puts `~/.swiftly/bin` first on `PATH` through `direnv`, for this project only.
- In a shell without the `direnv` hook, including Claude Code's, prefix each command: `direnv exec . swift build`.
- Before building, check that `swift --version` reports `swift-6.4.2-RELEASE`, not Xcode's `swiftlang-` build; stop and say so if it does not.
- `Package.swift` sets `platforms: [.macOS(.v26)]` for development only; it does not affect Linux.
- The Linux image is Swift 6.4.2 on Ubuntu 26.04 from `docker/Dockerfile`; `docker/` is a copy of the downstream service's build image and must stay identical to it apart from the opening comment.
- Never change the base image digest, Swift version or signing key here; change them in the downstream service's repository and copy the directory again.
- `Package.swift` starts with `// swift-tools-version: 6.4` and sets `swiftLanguageModes: [.v6]`.
- Every target, tests included, has the `swiftSettings` in `Package.swift`; never remove or weaken one, and never use `unsafeFlags`.
- `Package.resolved` is committed; commit it again whenever a dependency changes.

## Conventions

- Use Swift Testing, never XCTest.
- No sequence of received bytes may trap, allocate without bound or leave a parser unable to recover.
- Never mark a behaviour verified until it has run against the real camera or a capture from it.
- Never commit a camera's UID, password or an unredacted capture that holds them.
- The test camera's host, UID and credentials live in the git-ignored `camera.local.env`; read them from there, never hard-code them.
- Follow the Swift API Design Guidelines; every public declaration has a `///` comment starting with a one-sentence summary.
- Documentation for people working on the library goes in `/docs`; `README.md` is for people using it.
