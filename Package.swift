// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Keyfurl",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Keyfurl", targets: ["Keyfurl"])],
    targets: [
        .target(name: "KeyfurlCore", resources: [.copy("Resources/English.strings")]),
        .executableTarget(name: "Keyfurl", dependencies: ["KeyfurlCore"]),
        .testTarget(name: "KeyfurlCoreTests", dependencies: ["KeyfurlCore"])
    ]
)
