// swift-tools-version:5.9
import PackageDescription

// libchiaki is built separately with CMake into vendor/chiaki-ng/build (see README.md).
let root = Context.packageDirectory
let chiaki = "\(root)/vendor/chiaki-ng"
let brew = "/opt/homebrew"

let package = Package(
    name: "PS5Stream",
    platforms: [.macOS("27.0")],
    targets: [
        .target(
            name: "RenderShaders",
            path: "Sources/RenderShaders"
        ),
        .target(
            name: "FramePlanning",
            path: "Sources/FramePlanning"
        ),
        .target(
            name: "CPS5",
            path: "Sources/CPS5",
            cSettings: [
                .unsafeFlags([
                    "-I\(chiaki)/lib/include",
                    "-I\(chiaki)/build/lib/include",
                    "-I\(brew)/opt/opus/include/opus",
                    "-I\(brew)/opt/opus/include",
                ])
            ]
        ),
        .executableTarget(
            name: "PS5Stream",
            dependencies: ["CPS5", "FramePlanning", "RenderShaders"],
            path: "Sources/PS5Stream",
            linkerSettings: [
                .unsafeFlags([
                    "\(chiaki)/build/lib/libchiaki.a",
                    "\(chiaki)/build/third-party/libjerasure.a",
                    "\(chiaki)/build/third-party/libgf_complete.a",
                    "\(chiaki)/build/third-party/nanopb/libprotobuf-nanopb.a",
                    "\(chiaki)/build/third-party/curl/lib/libcurl.a",
                    // Static libraries are vendored or come from Homebrew, so the app runs on Macs without Homebrew.
                    "\(root)/vendor/openssl/lib/libssl.a", "\(root)/vendor/openssl/lib/libcrypto.a",
                    "\(brew)/opt/opus/lib/libopus.a", "\(brew)/opt/json-c/lib/libjson-c.a",
                    "\(root)/vendor/miniupnpc/lib/libminiupnpc.a", "\(root)/vendor/libevent/lib/libevent.a",
                    "\(root)/vendor/libevent/lib/libevent_pthreads.a", "\(root)/vendor/libnghttp2/lib/libnghttp2.a",
                    "-lz",
                ]),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
                .linkedFramework("IOKit"),
            ]
        ),
        .testTarget(
            name: "FramePlanningTests",
            dependencies: ["FramePlanning", "RenderShaders"],
            path: "Tests/FramePlanningTests"
        ),
        .executableTarget(
            name: "EnhancementProbe",
            dependencies: ["RenderShaders"],
            path: "Sources/EnhancementProbe"
        ),
    ]
)
