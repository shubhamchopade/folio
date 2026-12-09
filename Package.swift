// swift-tools-version: 6.0
import PackageDescription

let package = Package(name: "Folio", platforms: [.macOS(.v14)], products: [
    .executable(name: "Folio", targets: ["FolioApp"])
], dependencies: [
    .package(url: "https://github.com/swiftlang/swift-cmark.git", from: "0.7.0"),
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", .upToNextMinor(from: "1.21.0"))
], targets: [
    .systemLibrary(name: "CFolioArchive"),
    .target(name: "FolioCore", dependencies: ["CFolioArchive"]),
    .target(name: "FolioUI", dependencies: [
        "FolioCore",
        .product(name: "cmark-gfm", package: "swift-cmark"),
        .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        .product(name: "SwiftTerm", package: "SwiftTerm")
    ]),
    .executableTarget(name: "FolioApp", dependencies: ["FolioUI"]),
    .executableTarget(name: "FolioCoreTests", dependencies: ["FolioCore"], path: "Tests/FolioCoreTests"),
    .testTarget(name: "FolioSpecTests", dependencies: ["FolioCoreTests", "FolioCore"]),
    .executableTarget(name: "FolioRecoveryTests", dependencies: ["FolioCore"], path: "Tests/FolioRecoveryTests"),
    .executableTarget(name: "FolioWindowTests", dependencies: ["FolioCore", "FolioUI"], path: "Tests/FolioWindowTests")
])
