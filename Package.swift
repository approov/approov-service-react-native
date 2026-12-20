// swift-tools-version: 6.0
import PackageDescription

// React Native's SwiftPM autolinker resolves this package through the symlink
// <app>/ios/build/generated/autolinking/libs/approov_service_react_native. The local package paths
// below are relative to that symlink, not to the directory in node_modules.
//
// The package and product name must be the name in swiftpmConfig in package.json, which the
// autolinker reads.
let package = Package(
    name: "approov_service_react_native",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(
            name: "approov_service_react_native",
            targets: ["approov_service_react_native", "approov_service_react_native_objc"]
        ),
    ],
    dependencies: [
        // React Native's headers, and the generated code of the app
        .package(name: "ReactNative", path: "../../../../xcframeworks"),
        .package(name: "React-GeneratedCode", path: "../../../ios"),
        // Approov native SDK, with the same range as in the podspec
        .package(url: "https://github.com/approov/approov-ios-sdk.git", .upToNextMinor(from: "3.7.0")),
        // Structured headers
        .package(url: "https://github.com/apple/swift-http-structured-headers.git", .upToNextMinor(from: "1.4.0"))
    ],
    targets: [
        // SwiftPM does not allow two languages in one target. The Objective-C target depends on the
        // Swift target, which keeps the module name that apps import. The few ApproovService methods
        // that Swift calls are declared in ApproovServiceInterface.
        .target(
            name: "ApproovServiceInterface",
            path: "spm/ApproovServiceInterface"
        ),
        .target(
            name: "approov_service_react_native",
            dependencies: [
                "ApproovServiceInterface",
                .product(name: "Approov", package: "approov-ios-sdk"),
                .product(name: "RawStructuredFieldValues", package: "swift-http-structured-headers")
            ],
            path: "ios",
            exclude: ["ApproovURLSession/util/sig/LICENSE"],
            sources: ["ApproovServiceMutatorBridge.swift", "ApproovURLSession"]
        ),
        .target(
            name: "approov_service_react_native_objc",
            dependencies: [
                "approov_service_react_native",
                .product(name: "Approov", package: "approov-ios-sdk"),
                .product(name: "ReactHeaders", package: "ReactNative"),
                .product(name: "ReactNativeHeaders", package: "ReactNative"),
                .product(name: "ReactNativeDependenciesHeaders", package: "ReactNative"),
                .product(name: "ReactAppHeaders", package: "React-GeneratedCode")
            ],
            path: "ios",
            exclude: [
                "Approov.xcodeproj",
                "Approov.xcworkspace",
                "ApproovServiceMutatorBridge.swift",
                "ApproovURLSession"
            ],
            publicHeadersPath: "."
        )
    ],
    swiftLanguageModes: [.v5]
)
