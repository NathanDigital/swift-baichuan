// swift-tools-version: 6.4

import PackageDescription

let settings: [SwiftSetting] = [
  .strictMemorySafety(),
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("ImmutableWeakCaptures"),
]

let package = Package(
  name: "swift-baichuan",
  // The Mac is the development platform only; releases target Linux arm64.
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "Baichuan", targets: ["Baichuan"])
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.3"),
    .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
  ],
  targets: [
    .target(
      name: "Baichuan",
      dependencies: [
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "CryptoExtras", package: "swift-crypto"),
      ],
      swiftSettings: settings
    ),
    .testTarget(
      name: "BaichuanTests",
      dependencies: ["Baichuan"],
      swiftSettings: settings
    ),
  ],
  swiftLanguageModes: [.v6]
)
