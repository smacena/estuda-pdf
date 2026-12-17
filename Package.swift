// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EstudaPDF",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "EstudaPDF",
            path: "Sources/EstudaPDF"
        )
    ]
)
