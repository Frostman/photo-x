// swift-tools-version: 6.2
// PhotoXSMB: direct SMB for the mobile app (saved servers), kept out of
// PhotoXKit so that package stays free of third-party code.
//
// - CSMB2: libsmb2, the SMB client library (LGPL-2.1-or-later), compiled from
//   its own sources in Sources/CSMB2/libsmb2: the pinned upstream commit's
//   client library with PhotoX's patches (patches/, LGPL like the library;
//   each changed file says so at its top) applied, made by
//   scripts/fetch-libsmb2.sh and never edited by hand. Only include/shim.h
//   and include/module.modulemap are PhotoX's own (Apache-2.0), and they use
//   only libsmb2's public API; include/smb2 links to the library's public
//   headers so `<smb2/…>` resolves for the code that imports CSMB2.
// - PhotoXSMB: PhotoX's Swift layer over it (Apache-2.0, like the rest).
//
// Both ship as one dynamic framework inside the app. What lets anyone use a
// modified libsmb2 (LGPL-2.1 §6) is that the whole source is public: the
// library as built, PhotoX's patches and the scripts that build the app.
// PhotoXSMB depends on nothing else: the app adapts it to PhotoXKit's
// protocols, so no PhotoXKit code is copied into the framework.
import PackageDescription

let package = Package(
    name: "PhotoXSMB",
    platforms: [.iOS("27.2"), .macOS("27.0")],
    products: [
        .library(name: "PhotoXSMB", type: .dynamic, targets: ["PhotoXSMB"]),
    ],
    targets: [
        .target(
            name: "CSMB2",
            path: "Sources/CSMB2",
            exclude: [
                "libsmb2/include", "libsmb2/COPYING", "libsmb2/LICENCE-LGPL-2.1.txt", "libsmb2/README.PhotoX.md",
            ],
            sources: ["libsmb2/lib"],
            publicHeadersPath: "include",
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .define("_U_", to: "__attribute__((unused))"),
                .headerSearchPath("libsmb2/include/apple"),
                .headerSearchPath("libsmb2/include"),
                .headerSearchPath("libsmb2/include/smb2"),
                .headerSearchPath("libsmb2/lib"),
                // Upstream's size_t/int conversions (its own code, 20 spots);
                // the only warning it raises here.
                .unsafeFlags(["-Wno-shorten-64-to-32"]),
            ]
        ),
        .target(name: "PhotoXSMB", dependencies: ["CSMB2"]),
        // Tests only: resolves one reserved test name to an address that
        // never answers, then 127.0.0.1 (PhotoX's own, Apache-2.0).
        .target(name: "CSMB2TestResolver", path: "Tests/CSMB2TestResolver"),
        .testTarget(name: "PhotoXSMBTests", dependencies: ["PhotoXSMB", "CSMB2TestResolver"]),
    ]
)
