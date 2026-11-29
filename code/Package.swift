// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ExportViewer",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "ExportCore", targets: ["ExportCore"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.21")
    ],
    targets: [
        .target(name: "ExportCore", dependencies: ["ZIPFoundation"]),
        .executableTarget(name: "ExportViewer", dependencies: ["ExportCore"]),
        .testTarget(name: "ExportCoreTests", dependencies: ["ExportCore", "ZIPFoundation"])
    ]
)
