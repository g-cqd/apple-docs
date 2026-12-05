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
        .package(url: "https://github.com/g-cqd/Aemi.git", revision: "b86504c0479f3e566490e447febc8d70a621822b"),
        .package(url: "https://github.com/g-cqd/AemiJSON.git", revision: "c8279962315caa365e273f85da512b64ac046e6b"),
        .package(url: "https://github.com/g-cqd/AemiMCP.git", revision: "ea5198c9320790f463e4b3da18440584c1ce9c9f"),
        .package(url: "https://github.com/g-cqd/AemiSearch.git", revision: "88cbbd76d7b8a6c9eeaa182d49bc66b9f44fd549"),
        .package(url: "https://github.com/g-cqd/AemiHTML.git", revision: "f4d600ea8a1185501a5ac722aa820763b35ce4b4"),
        .package(
            url: "https://github.com/g-cqd/AemiMarkdown.git",
            revision: "300b1997f1386f7f2fc0eb0b0aedcbce46ee9623"
        ),
        .package(url: "https://github.com/g-cqd/AemiRegex.git", revision: "0afa4b8ec39dee2b75002e69fe95dea2ae7ecf12"),
        .package(url: "https://github.com/g-cqd/AemiHMMML.git", revision: "809f68b0199cc6950bdd686f9355c99a78f1a4ca"),
        .package(
            url: "https://github.com/g-cqd/AemiProtobuf.git",
            revision: "6813c56fddf7cd43787bc5e8225fa242f64c91db"
        ),
        .package(url: "https://github.com/g-cqd/URLBuilder.git", revision: "231da6bfa3e03468b669b7303c791120a930068b"),
        .package(url: "https://github.com/g-cqd/AemiHTTP.git", revision: "25309673cd9dfaf09d6e46fcbf0d11c2f07f1cd8"),
        .package(url: "https://github.com/g-cqd/Abysm.git", revision: "db4268016b2680df58591a6e47c6348d29ffe0df"),
        .package(url: "https://github.com/g-cqd/Obfuscation.git", revision: "bc2da6d21a5b6b6607b6080bdfadf79dc82dd1f2"),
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
                .product(name: "URLBuilder", package: "URLBuilder")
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
