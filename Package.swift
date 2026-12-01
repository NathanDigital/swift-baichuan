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
  targets: [
    .target(
      name: "Baichuan",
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
