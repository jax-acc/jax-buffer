// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "PetCore",
  platforms: [
    .macOS(.v14),
  ],
  products: [
    .library(name: "PetCore", targets: ["PetCore"]),
  ],
  targets: [
    .target(
      name: "PetCore",
      path: "Sources/PetCore"
    ),
    .testTarget(
      name: "PetCoreTests",
      dependencies: ["PetCore"],
      path: "Tests/PetCoreTests"
    ),
  ]
)
