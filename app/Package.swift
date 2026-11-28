// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MarketLeads",
    platforms: [.macOS(.v26)],
    targets: [.executableTarget(name: "MarketLeads", linkerSettings: [.linkedLibrary("sqlite3")])]
)
