// swift-tools-version: 6.2
import PackageDescription

// There is no app bundle, so the Info.plist (camera usage string etc.) is embedded
// directly in the executable's __TEXT,__info_plist section.
let infoPlist = Context.packageDirectory + "/Sources/WallpaperScope/Info.plist"

let package = Package(
    name: "WallpaperScope",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "WallpaperScope", targets: ["WallpaperScope"]),
        .library(name: "WallpaperScopeCore", targets: ["WallpaperScopeCore"]),
    ],
    targets: [
        .target(
            name: "WallpaperScopeCore",
            // `swift build` does not compile .metal files; they ship as source and
            // are compiled at runtime by ShaderLibrary.
            resources: [.copy("Shaders")]
        ),
        .executableTarget(
            name: "WallpaperScope",
            dependencies: ["WallpaperScopeCore"],
            exclude: ["Info.plist"],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", infoPlist,
                ])
            ]
        ),
        .testTarget(
            name: "WallpaperScopeCoreTests",
            dependencies: ["WallpaperScopeCore"]
        ),
    ]
)
