// swift-tools-version: 6.2
// PhotoXKit: the shared, UI-free code of PhotoX. Used by the iPhone/iPad app
// (Apps/PhotoXMobile) now and by the Mac rebuild later.
//
// Dependencies run one way: Model ← Files ← Metadata ← Sidecar / Indexing;
// Imaging and Overlay depend on Model only. Nothing here imports UIKit,
// AppKit or SwiftUI.
import PackageDescription

let package = Package(
    name: "PhotoXKit",
    platforms: [.iOS("27.2"), .macOS("27.0")],
    products: [
        .library(name: "PhotoXModel", targets: ["PhotoXModel"]),
        .library(name: "PhotoXFiles", targets: ["PhotoXFiles"]),
        .library(name: "PhotoXMetadata", targets: ["PhotoXMetadata"]),
        .library(name: "PhotoXSidecar", targets: ["PhotoXSidecar"]),
        .library(name: "PhotoXIndexing", targets: ["PhotoXIndexing"]),
        .library(name: "PhotoXImaging", targets: ["PhotoXImaging"]),
        .library(name: "PhotoXOverlay", targets: ["PhotoXOverlay"]),
        // Fakes for tests (in-memory FileSystem). Never linked into the app.
        .library(name: "PhotoXTestSupport", targets: ["PhotoXTestSupport"]),
    ],
    targets: [
        .target(name: "PhotoXModel"),
        .target(name: "PhotoXFiles", dependencies: ["PhotoXModel"]),
        .target(name: "PhotoXMetadata", dependencies: ["PhotoXModel", "PhotoXFiles"]),
        .target(name: "PhotoXSidecar", dependencies: ["PhotoXModel", "PhotoXFiles", "PhotoXMetadata"]),
        .target(name: "PhotoXIndexing", dependencies: ["PhotoXModel", "PhotoXFiles", "PhotoXMetadata", "PhotoXSidecar"]),
        .target(name: "PhotoXImaging", dependencies: ["PhotoXModel"]),
        .target(name: "PhotoXOverlay", dependencies: ["PhotoXModel"]),
        .target(name: "PhotoXTestSupport", dependencies: ["PhotoXModel", "PhotoXFiles"]),

        .testTarget(name: "PhotoXModelTests", dependencies: ["PhotoXModel"]),
        .testTarget(name: "PhotoXFilesTests", dependencies: ["PhotoXFiles", "PhotoXTestSupport"]),
        .testTarget(name: "PhotoXMetadataTests", dependencies: ["PhotoXMetadata", "PhotoXModel", "PhotoXFiles", "PhotoXTestSupport"]),
        .testTarget(name: "PhotoXSidecarTests", dependencies: ["PhotoXSidecar", "PhotoXModel", "PhotoXFiles", "PhotoXTestSupport"]),
        .testTarget(name: "PhotoXIndexingTests", dependencies: ["PhotoXIndexing", "PhotoXModel", "PhotoXFiles", "PhotoXSidecar", "PhotoXTestSupport"]),
        .testTarget(name: "PhotoXImagingTests", dependencies: ["PhotoXImaging"]),
        .testTarget(name: "PhotoXOverlayTests", dependencies: ["PhotoXOverlay"]),
    ]
)
