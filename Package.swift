// swift-tools-version:6.0
import PackageDescription

let ffmpeg = Context.packageDirectory + "/vendor/ffmpeg"
let libs = ["avfilter", "avformat", "avcodec", "swresample", "swscale", "avutil", "dav1d", "xml2", "bz2", "z", "iconv"]
let package = Package(
    name: "Sonora",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "CSonora",
            cSettings: [.unsafeFlags(["-I\(ffmpeg)/include", "-O2"])],
            linkerSettings: [.unsafeFlags(["-L\(ffmpeg)/lib"])]
                + libs.map { .linkedLibrary($0) }
                + ["VideoToolbox", "CoreMedia", "CoreVideo", "CoreFoundation", "Security"].map { .linkedFramework($0) }
        ),
        .executableTarget(name: "Sonora", dependencies: ["CSonora"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "SonoraTests", dependencies: ["Sonora"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
