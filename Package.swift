// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ADE",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ADE", targets: ["ADE"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.21.0")
    ],
    targets: [
        .executableTarget(
            name: "ADE",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/ADE"
        )
    ]
)
