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
        .package(url: "https://github.com/g-cqd/Aemi.git", revision: "5e703037a59e4cc3bb4c9fbe3da135092bb9e4e5"),
        .package(url: "https://github.com/g-cqd/AemiJSON.git", revision: "7c6557c35e9597ffeb47c23ca66054ca2d3fd1e7"),
        .package(url: "https://github.com/g-cqd/AemiMCP.git", revision: "a2aca017aaca1be6b40d7ba6e47aef3b599ebc0b"),
        .package(url: "https://github.com/g-cqd/AemiSearch.git", revision: "fc7d31497d7d7cc279db1b4fad6871af9b67744a"),
        .package(url: "https://github.com/g-cqd/AemiHTML.git", revision: "2d66758ae9c6df84e3dd28019d3f15149017ae63"),
        .package(
            url: "https://github.com/g-cqd/AemiMarkdown.git",
            revision: "68806fc4f624cf4c3730b0e494cf76a3bd90124c"
        ),
        .package(url: "https://github.com/g-cqd/AemiRegex.git", revision: "c8ceb2a773b212d49fd97701f995ee05c39c5034"),
        .package(url: "https://github.com/g-cqd/AemiHMMML.git", revision: "c7900629e05de74409af6f2be7c302c06f840514"),
        .package(
            url: "https://github.com/g-cqd/AemiProtobuf.git",
            revision: "4657a00e25d6a97b17cda245a1f2ed0a709cb411"
        ),
        .package(url: "https://github.com/g-cqd/AemiURL.git", revision: "9b539e2745b6b8c7844eb52d9f5a0c63a85d73c1"),
        .package(url: "https://github.com/g-cqd/AemiHTTP.git", revision: "236181ddb86708d08e6c28a09c193fbf8001be67"),
        .package(url: "https://github.com/g-cqd/Abysm.git", revision: "1d77a6ac19671b6b1d29cf335a7d6cc3c07f5855"),
        .package(url: "https://github.com/g-cqd/Obfuscation.git", revision: "cae0d1dffde321b945399930abf1e748b86e3780"),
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
