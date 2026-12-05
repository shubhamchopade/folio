// swift-tools-version: 6.0
import PackageDescription

let package = Package(name: "Folio", platforms: [.macOS(.v14)], products: [
    .executable(name: "Folio", targets: ["FolioApp"])
], targets: [
    .target(name: "FolioCore"),
    .target(name: "FolioUI", dependencies: ["FolioCore"]),
    .executableTarget(name: "FolioApp", dependencies: ["FolioUI"]),
    .executableTarget(name: "FolioCoreTests", dependencies: ["FolioCore"], path: "Tests/FolioCoreTests"),
    .testTarget(name: "FolioSpecTests", dependencies: ["FolioCoreTests", "FolioCore"]),
    .executableTarget(name: "FolioWindowTests", dependencies: ["FolioCore", "FolioUI"], path: "Tests/FolioWindowTests")
])
