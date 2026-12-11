// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "CardioKit",
    platforms: [.iOS(.v18), .watchOS(.v11), .macOS(.v14)],
    products: [.library(name: "CardioKit", targets: ["CardioKit"])],
    targets: [
        .target(name: "CardioKit", resources: [.copy("Resources/Models")]),
        .executableTarget(name: "cardio-gen", dependencies: ["CardioKit"]),
        .testTarget(name: "CardioKitTests", dependencies: ["CardioKit"]),
    ],
    swiftLanguageModes: [.v5
    ]
)
