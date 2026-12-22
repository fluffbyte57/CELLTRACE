// swift-tools-version: 5.9
// This manifest is NOT how the app is built (open CellScope.xcodeproj for that).
// It exposes the platform-independent core so its tests run on Windows, Linux and macOS: `swift test`.
import PackageDescription

let package = Package(
    name: "CellScopeCore",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "CellScopeCore",
            path: "CellScope",
            exclude: ["App", "Views", "Resources"],
            sources: [
                "Models/Geo.swift",
                "Models/RadioTechnology.swift",
                "Models/CellularSnapshot.swift",
                "Models/ObservationRecord.swift",
                "Services/SamplingPolicy.swift",
                "Services/ExportService.swift",
                "Research/TriangulationEngine.swift",
                "Research/TowerDatasetImporter.swift",
                "Research/DistanceModels.swift",
                "Research/FieldTestParser.swift",
                "Research/DirectionLocator.swift",
                "Research/TowerIdentifier.swift",
                "Research/TestPhoneReport.swift",
                "Research/CellLocator.swift",
                "Services/LinkCrypto.swift",
            ]
        ),
        .testTarget(name: "CellScopeCoreTests", dependencies: ["CellScopeCore"]),
    ]
)
