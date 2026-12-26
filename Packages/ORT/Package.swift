// swift-tools-version:5.9
// ONNX Runtime for Carvus. Microsoft's onnxruntime-swift-package-manager repo was removed from GitHub in
// Nov 2026, so this vendors the same Objective-C bindings (objectivec/, MIT, from microsoft/onnxruntime
// v1.24.2) and uses Microsoft's official iOS xcframework from the Microsoft.ML.OnnxRuntime 1.24.2 NuGet
// package, which CI downloads (sha256-pinned) into onnxruntime.xcframework (see .github/workflows/build-ipa.yml).
import PackageDescription

let package = Package(
    name: "ORT",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "onnxruntime", targets: ["OnnxRuntimeBindings"]),
    ],
    targets: [
        .target(
            name: "OnnxRuntimeBindings",
            dependencies: ["onnxruntime"],
            path: "objectivec",
            cxxSettings: [
                .define("SPM_BUILD"),
                .unsafeFlags(["-fobjc-arc-exceptions"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-ObjC"]),
                .linkedLibrary("c++"),
                .linkedFramework("Foundation"),
                .linkedFramework("CoreML"),
            ]
        ),
        .binaryTarget(name: "onnxruntime", path: "onnxruntime.xcframework"),
    ],
    cxxLanguageStandard: .cxx20
)
