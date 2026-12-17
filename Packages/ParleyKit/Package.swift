// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ParleyKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MumbleCore", targets: ["MumbleCore"]),
        .library(name: "MumbleAudio", targets: ["MumbleAudio"]),
        .library(name: "MumbleRichText", targets: ["MumbleRichText"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.42.1"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.10.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.15.0"),
        .package(url: "https://github.com/apple/swift-asn1.git", from: "1.4.0"),
    ],
    targets: [
        // MARK: C libraries (vendored by Tools/vendor-c-libs.sh)

        .target(
            name: "COpus",
            exclude: ["COPYING"],
            cSettings: [
                .define("OPUS_BUILD"),
                .define("USE_ALLOCA"),
                .define("HAVE_LRINT"),
                .define("HAVE_LRINTF"),
                .define("NDEBUG", .when(configuration: .release)),
                .headerSearchPath("celt"),
                .headerSearchPath("silk"),
                .headerSearchPath("silk/float"),
                .headerSearchPath("src"),
                // Always optimised: unoptimised Opus is very slow (and says so with a warning),
                // which also slows down Debug builds and tests. Upstream code, left unchanged:
                // its 64-to-32-bit conversions are range-checked by Opus, so that warning is off.
                .unsafeFlags(["-O2", "-Wno-shorten-64-to-32"]),
            ]
        ),
        /// Swift-callable wrappers for Opus' variadic ctl functions.
        .target(name: "COpusShim", dependencies: ["COpus"]),
        .target(
            name: "CSpeexJitter",
            exclude: ["COPYING"],
            cSettings: [
                .define("FLOATING_POINT"),
                .define("EXPORT", to: ""),
            ]
        ),

        // MARK: Swift

        /// Generated from Protos/*.proto by Tools/generate-proto.sh.
        .target(
            name: "MumbleProto",
            dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")]
        ),
        /// Protocol, server model, crypto, transport. No AppKit / UI.
        .target(
            name: "MumbleCore",
            dependencies: [
                "MumbleProto",
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "SwiftASN1", package: "swift-asn1"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        /// Audio engine, Opus codec, jitter buffer, mixer.
        .target(
            name: "MumbleAudio",
            dependencies: ["COpus", "COpusShim", "CSpeexJitter"]
        ),

        /// Mumble's HTML (messages, comments, descriptions) → attributed text and images,
        /// without WebKit and without loading anything from the network.
        .target(name: "MumbleRichText"),

        // MARK: Tests

        .testTarget(name: "MumbleCoreTests", dependencies: ["MumbleCore"]),
        .testTarget(name: "MumbleAudioTests", dependencies: ["MumbleAudio"]),
        .testTarget(name: "MumbleRichTextTests", dependencies: ["MumbleRichText"]),
    ]
)
