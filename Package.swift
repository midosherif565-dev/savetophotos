// swift-tools-version: 6.0
// Mirror of SaveToPhotos/project.yml for xtool, which builds SwiftPM packages
// rather than Xcode projects. The XcodeGen project stays as it is: the macOS
// workflow keeps using it, and this file only describes the same sources to a
// second toolchain.
import PackageDescription

let package = Package(
    name: "SaveToPhotos",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "SaveToPhotos", targets: ["SaveToPhotos"]),
        .library(name: "SaveToPhotosShare", targets: ["SaveToPhotosShare"])
    ],
    targets: [
        // Same dynamic runtime the Xcode project embeds. Downloaded by CI, never
        // committed.
        .binaryTarget(name: "Python", path: "SaveToPhotos/Vendor/Python.xcframework"),
        .target(name: "SaveCore", path: "SaveToPhotos/Sources/SaveCore"),
        .target(name: "SaveToPhotos",
                dependencies: ["SaveCore"],
                path: "SaveToPhotos/Sources/SaveToPhotos"),
        .target(name: "SaveToPhotosShare",
                dependencies: ["SaveCore"],
                path: "SaveToPhotos/Sources/SaveToPhotosShare"),
        .testTarget(name: "SaveCoreTests",
                    dependencies: ["SaveCore"],
                    path: "SaveToPhotos/Tests/SaveCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
