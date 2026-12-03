// swift-tools-version: 6.0
import PackageDescription

// AppKit selects its window design using the linked SDK. Give Clang the SDK explicitly
// because SwiftPM's --sysroot alone can stamp the deployment target into both version fields.
let appLinkerSettings: [LinkerSetting] = Context.environment["SDKROOT"].map { sdk in
    [.unsafeFlags(["-Xclang-linker", "-isysroot", "-Xclang-linker", sdk], .when(platforms: [.macOS]))]
} ?? []

let package = Package(
    name: "OBDVektor",
    defaultLocalization: "de",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "OBDVektor", targets: ["ApexApp"]),
        .executable(name: "OBDVektorAgentBridge", targets: ["OBDVektorAgentBridge"]),
        .library(name: "ApexCore", targets: ["ApexCore"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "ApexCore", dependencies: ["CSQLite"], resources: [.process("Resources")]),
        .target(name: "ApexAgentCore"),
        .executableTarget(name: "OBDVektorAgentBridge", dependencies: ["ApexAgentCore"]),
        .executableTarget(
            name: "ApexApp",
            dependencies: ["ApexCore", "ApexAgentCore"],
            resources: [.process("Resources")],
            linkerSettings: appLinkerSettings
        ),
        .testTarget(name: "ApexCoreTests", dependencies: ["ApexCore", "ApexAgentCore"]),
        .testTarget(name: "ApexAppTests", dependencies: ["ApexApp", "ApexCore", "ApexAgentCore"], resources: [.process("Fixtures/Resources")])
    ],
    swiftLanguageModes: [.v6]
)
