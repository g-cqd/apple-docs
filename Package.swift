// swift-tools-version: 6.4
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("StrictMemorySafety"),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .treatAllWarnings(as: .error),
    .unsafeFlags(["-Xfrontend", "-warn-long-expression-type-checking=500"])
]

let libProducts = [
    "AppleDocsCore", "AppleDocsKernels", "AppleDocsStorage", "AppleDocsSearch",
    "AppleDocsContent", "AppleDocsOutput", "AppleDocsSources", "AppleDocsPipeline",
    "AppleDocsSetup", "AppleDocsCommands", "AppleDocsMCP", "AppleDocsWeb"
]
.map { Product.library(name: $0, targets: [$0]) }

let package = Package(
    name: "apple-docs",
    platforms: [.macOS("15.6")],
    products: [
        .executable(name: "apple-docs", targets: ["apple-docs"]),
        .executable(name: "AppleDocsKernelsProbe", targets: ["AppleDocsKernelsProbe"])
    ] + libProducts,
    dependencies: [
        .package(url: "https://github.com/g-cqd/Aemi.git", revision: "c78245d7034063405df05b510c055435d3349bca"),
        .package(url: "https://github.com/g-cqd/AemiJSON.git", revision: "b84651921105bd24c3e9b820f7641c8bc351706b"),
        .package(url: "https://github.com/g-cqd/AemiMCP.git", revision: "32bd1099a6a3cb8d0cd2bd1b7bea936d614e597c"),
        .package(url: "https://github.com/g-cqd/AemiSearch.git", revision: "0ef473d1721b9a5e97d4a5709b2e088cf2ff183c"),
        .package(url: "https://github.com/g-cqd/AemiHTML.git", revision: "614004f2a5cc50015fc35837d2159bc6586d9fca"),
        .package(
            url: "https://github.com/g-cqd/AemiMarkdown.git",
            revision: "ed387e6d4f2584231a9028ffea3494b95c8e63d4"
        ),
        .package(url: "https://github.com/g-cqd/AemiRegex.git", revision: "29c4ab374f5639a6f47c29c144e071bf37f4bbd7"),
        .package(url: "https://github.com/g-cqd/AemiHMMML.git", revision: "c48a5bfabd440fda253f86f72b7000aee9e571a1"),
        .package(
            url: "https://github.com/g-cqd/AemiProtobuf.git",
            revision: "ecb2241a372474c98b5596251a7cb8682d7ae169"
        ),
        .package(url: "https://github.com/g-cqd/AemiURL.git", revision: "b81cb76517a8312c94e23d8bd9452e1214ea6762"),
        .package(url: "https://github.com/g-cqd/AemiHTTP.git", revision: "163c96962b1279ad7e2ef3ed36eca19aca4e7ec4"),
        .package(url: "https://github.com/g-cqd/Abysm.git", revision: "9e9d9e6ef75bc2760116875d117ac81eaa9bd83d"),
        .package(url: "https://github.com/g-cqd/Obfuscation.git", revision: "2e3cc5193d48b2c526ca6d586f9d41e15b702302"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", .upToNextMinor(from: "1.8.2")),
        .package(url: "https://github.com/apple/swift-collections.git", from: "1.1.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
        .package(url: "https://github.com/apple/swift-system.git", from: "1.8.1"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", .upToNextMinor(from: "1.0.2"))
    ],
    targets: [
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "CAppleDocsKernels",
            path: "Sources/CAppleDocsKernels",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-O3"])]
        ),
        .target(
            name: "AppleDocsKernels",
            dependencies: ["CAppleDocsKernels"],
            path: "Sources/AppleDocsKernels",
            swiftSettings: strictSettings
        ),
        .executableTarget(
            name: "AppleDocsKernelsProbe",
            dependencies: ["AppleDocsKernels"],
            path: "Sources/AppleDocsKernelsProbe",
            swiftSettings: strictSettings
        ),
        .target(name: "AppleDocsCore", dependencies: [], path: "Sources/AppleDocsCore", swiftSettings: strictSettings),
        .target(
            name: "AppleDocsStorage",
            dependencies: ["AppleDocsCore", "CSQLite", .product(name: "HTTPZstd", package: "AemiHTTP")],
            path: "Sources/AppleDocsStorage",
            exclude: ["Resources"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsContent",
            dependencies: [
                "AppleDocsCore", .product(name: "AemiHTML", package: "AemiHTML"),
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "AemiMarkdown", package: "AemiMarkdown"),
                .product(name: "AemiYAML", package: "AemiHMMML"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/AppleDocsContent",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsSearch",
            dependencies: [
                "AppleDocsCore", "AppleDocsKernels", "AppleDocsStorage",
                .product(name: "AemiSearch", package: "AemiSearch"),
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/AppleDocsSearch",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsOutput",
            dependencies: [
                "AppleDocsCore", .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/AppleDocsOutput",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsSources",
            dependencies: [
                "AppleDocsContent", "AppleDocsCore", .product(name: "AemiHTML", package: "AemiHTML"),
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "AemiRegex", package: "AemiRegex"),
                .product(name: "OrderedCollections", package: "swift-collections"),
                .product(name: "HTTPClient", package: "AemiHTTP"), .product(name: "HTTPCore", package: "AemiHTTP"),
                .product(name: "URLBuilder", package: "AemiURL")
            ],
            path: "Sources/AppleDocsSources",
            exclude: ["Resources"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsPipeline",
            dependencies: [
                "AppleDocsCore", "AppleDocsContent", "AppleDocsSearch", "AppleDocsSources", "AppleDocsStorage",
                .product(name: "AemiDigest", package: "Aemi"),
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/AppleDocsPipeline",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsSetup",
            dependencies: [
                "AppleDocsCore", "AppleDocsStorage",
                .product(name: "AemiDigest", package: "Aemi"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system")
            ],
            path: "Sources/AppleDocsSetup",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsSetupDarwin",
            dependencies: [
                "AppleDocsSetup", "AppleDocsStorage",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "HTTPDeflate", package: "AemiHTTP"),
                .product(name: "Abysm", package: "Abysm", condition: .when(platforms: [.macOS])),
                .product(name: "Obfuscation", package: "Obfuscation", condition: .when(platforms: [.macOS]))
            ],
            path: "Sources/AppleDocsSetupDarwin",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsCommands",
            dependencies: [
                "AppleDocsContent", "AppleDocsCore", "AppleDocsOutput",
                "AppleDocsSearch", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsStorage",
                .product(name: "AemiHTTP", package: "AemiHTTP"), .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/AppleDocsCommands",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsMCP",
            dependencies: [
                "AppleDocsCommands", "AppleDocsCore", "AppleDocsOutput", "AppleDocsSearch", "AppleDocsStorage",
                .product(name: "AemiJSONCore", package: "AemiJSON"), .product(name: "AemiJSONRPC", package: "AemiJSON"),
                .product(name: "AemiHTTP", package: "AemiHTTP"),
                .product(name: "AemiMCP", package: "AemiMCP"), .product(name: "AemiMCPHTTP", package: "AemiMCP"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/AppleDocsMCP",
            exclude: ["Resources"],
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsWeb",
            dependencies: [
                "AppleDocsCommands", "AppleDocsContent", "AppleDocsCore", "AppleDocsOutput",
                "AppleDocsSearch", "AppleDocsStorage",
                .product(name: "AemiKernel", package: "Aemi"), .product(name: "AemiLexers", package: "Aemi"),
                .product(name: "AemiMarkdown", package: "AemiMarkdown"),
                .product(name: "AemiHTTP", package: "AemiHTTP"),
                .product(name: "HTTPDeflate", package: "AemiHTTP"), .product(name: "HTTPZstd", package: "AemiHTTP"),
                .product(name: "AemiJSONCore", package: "AemiJSON"), .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Sources/AppleDocsWeb",
            exclude: ["Resources"],
            swiftSettings: strictSettings
        ),
        .executableTarget(
            name: "apple-docs",
            dependencies: [
                "AppleDocsCommands", "AppleDocsCore", "AppleDocsMCP", "AppleDocsOutput", "AppleDocsPipeline",
                "AppleDocsSearch", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsSources",
                "AppleDocsStorage", "AppleDocsWeb",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            path: "Sources/apple-docs",
            swiftSettings: strictSettings
        ),
        .target(
            name: "AppleDocsTestSupport",
            dependencies: [],
            path: "Tests/AppleDocsTestSupport",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsQualityTests",
            dependencies: ["AppleDocsTestSupport"],
            path: "Tests/AppleDocsQualityTests",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsCoreTests",
            dependencies: [
                "AppleDocsCore", "AppleDocsOutput", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsStorage"
            ],
            path: "Tests/AppleDocsCoreTests",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsStorageTests",
            dependencies: ["AppleDocsCore", "AppleDocsStorage"],
            path: "Tests/AppleDocsStorageTests",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsSearchTests",
            dependencies: [
                "AppleDocsCore", "AppleDocsSearch", "AppleDocsStorage",
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiSearch", package: "AemiSearch")
            ],
            path: "Tests/AppleDocsSearchTests",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsMCPTests",
            dependencies: [
                "AppleDocsCommands", "AppleDocsCore", "AppleDocsMCP", "AppleDocsOutput", "AppleDocsSearch",
                "AppleDocsStorage",
                .product(name: "AemiHTTP", package: "AemiHTTP"), .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "AemiJSONRPC", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Tests/AppleDocsMCPTests",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsSetupTests",
            dependencies: [
                "AppleDocsCommands", "AppleDocsContent", "AppleDocsCore", "AppleDocsOutput", "AppleDocsPipeline",
                "AppleDocsSearch", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsSources", "AppleDocsStorage"
            ],
            path: "Tests/AppleDocsSetupTests",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsContentTests",
            dependencies: [
                "AppleDocsContent", "AppleDocsCore", "AppleDocsOutput",
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ],
            path: "Tests/AppleDocsContentTests",
            resources: [.copy("Fixtures")],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsKernelsTests",
            dependencies: ["AppleDocsKernels"],
            path: "Tests/AppleDocsKernelsTests",
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "AppleDocsWebTests",
            dependencies: [
                "AppleDocsCommands", "AppleDocsCore", "AppleDocsStorage", "AppleDocsWeb",
                .product(name: "AemiHTTP", package: "AemiHTTP"),
                .product(name: "AemiJSONCore", package: "AemiJSON")
            ],
            path: "Tests/AppleDocsWebTests",
            swiftSettings: strictSettings
        )
    ]
)
