// swift-tools-version:5.9
// Prebuilt llama.cpp for iOS (Metal). To update: pick a release tag from
// https://github.com/ggml-org/llama.cpp/releases, then set the URL and run
// `swift package compute-checksum llama-<tag>-xcframework.zip` (or sha256sum).
import PackageDescription

let package = Package(
    name: "LlamaBinary",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LlamaBinary", targets: ["llama"])
    ],
    targets: [
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b10752/llama-b10752-xcframework.zip",
            checksum: "7827227510bd6ef46552f169fe647b899c9a68418d5e024cb35ec3ab6b8dd71f"
        )
    ]
)
