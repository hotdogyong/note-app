// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "voicecli", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../app/Vendor/TranscribeCpp")],
    targets: [.executableTarget(name: "voicecli", dependencies: ["TranscribeCpp"], path: "Sources/voicecli")])
