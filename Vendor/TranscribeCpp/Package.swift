// swift-tools-version: 5.9
import PackageDescription

// 在 iPad 上跑語音模型的函式庫 transcribe.cpp（MIT 授權，https://github.com/handy-computer/transcribe.cpp）v0.6.0。
// Sources/ 是它的 bindings/swift 原封不動複製過來的；編好的程式庫從它的 GitHub release 下載，用 checksum 確認沒被換過。
// 要升級：換掉 Sources/、版本號、checksum（release 那個 zip 的 sha256）。
let package = Package(
    name: "TranscribeCpp",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "TranscribeCpp", targets: ["TranscribeCpp"])],
    targets: [
        .binaryTarget(
            name: "CTranscribe",
            url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
            checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"
        ),
        .target(
            name: "TranscribeCpp",
            dependencies: ["CTranscribe"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
            ]
        ),
    ]
)
