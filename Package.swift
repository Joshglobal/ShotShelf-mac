// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "ShotShelf", platforms: [.macOS(.v13)], products: [.executable(name: "ShotShelf", targets: ["ShotShelf"])], targets: [.executableTarget(name: "ShotShelf")])
