// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SugarBalloon",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SugarBalloon", targets: ["SugarBalloon"]),
        .executable(name: "SugarBalloonChromeHost", targets: ["ChromeHost"])
    ],
    targets: [
        .target(name: "SystemMetrics", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "SugarBalloon", dependencies: ["SystemMetrics"]),
        .executableTarget(name: "ChromeHost", dependencies: ["SystemMetrics"]),
        .testTarget(name: "SugarBalloonTests", dependencies: ["SugarBalloon"])
    ],
    swiftLanguageModes: [.v5]
)
