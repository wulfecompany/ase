// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Ase",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Auto-updates. Keep in sync with SPARKLE_VERSION in scripts/setup-sparkle-tools.sh.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        // xxHash (BSD 2-Clause): fast file fingerprints and full hashes.
        .target(name: "CXXHash", path: "Sources/CXXHash"),
        // Blackmagic RAW SDK bridge: frames and clip details from .braw files.
        .target(
            name: "CBRAW",
            path: "Sources/CBRAW",
            cxxSettings: [.unsafeFlags(["-Wno-deprecated-declarations"])],
            linkerSettings: [.linkedFramework("CoreFoundation")]
        ),
        .executableTarget(
            name: "Ase",
            dependencies: ["CXXHash", "CBRAW", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Ase",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                // Sparkle.framework and BlackmagicRawAPI.framework live in Ase.app/Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
