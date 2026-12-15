// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "JaxBuffer",
  platforms: [
    .macOS(.v14),
  ],
  products: [
    .library(name: "BufferDomain", targets: ["BufferDomain"]),
    .library(name: "SettingsDomain", targets: ["SettingsDomain"]),
    .library(name: "PetScenarios", targets: ["PetScenarios"]),
    .executable(name: "JaxBufferApp", targets: ["JaxBufferApp"]),
  ],
  dependencies: [
    .package(path: "Packages/PetCore"),
  ],
  targets: [
    .target(
      name: "BufferDomain",
      dependencies: ["PetCore"],
      path: "Sources/BufferDomain"
    ),
    .target(
      name: "SettingsDomain",
      dependencies: ["PetCore"],
      path: "Sources/SettingsDomain"
    ),
    .target(
      name: "PetScenarios",
      dependencies: ["PetCore"],
      path: "Sources/PetScenarios"
    ),
    .executableTarget(
      name: "JaxBufferApp",
      dependencies: ["PetCore", "BufferDomain", "SettingsDomain", "PetScenarios"],
      path: "Sources/JaxBufferApp",
      resources: [
        .copy("Resources/BuiltInPacks"),
        .copy("Resources/PluginPacks"),
        .copy("Resources/AppIcons"),
      ]
    ),
    .testTarget(
      name: "BufferDomainTests",
      dependencies: ["BufferDomain", "SettingsDomain", "PetScenarios", "PetCore", "JaxBufferApp"],
      path: "Tests/BufferDomainTests"
    ),
  ]
)
