// swift-tools-version: 6.4
import PackageDescription

func strictTarget(_ name: String, _ dependencies: [Target.Dependency] = []) -> Target {
    .target(name: name, dependencies: dependencies, path: "Sources/\(name)", swiftSettings: strictSettings)
}

func strictTest(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
    .testTarget(name: name, dependencies: dependencies, path: "Tests/\(name)", swiftSettings: strictSettings)
}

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
    "AppleDocsSetup", "AppleDocsExtensions", "AppleDocsCommands", "AppleDocsMCP", "AppleDocsWeb"
]
.map { Product.library(name: $0, targets: [$0]) }

let package = Package(
    name: "apple-docs",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "apple-docs", targets: ["apple-docs"]),
        .executable(name: "AppleDocsKernelsProbe", targets: ["AppleDocsKernelsProbe"])
    ] + libProducts,
    dependencies: [
        .package(url: "https://github.com/g-cqd/Aemi.git", from: "0.1.14"),
        .package(url: "https://github.com/g-cqd/AemiJSON.git", from: "0.2.12"),
        .package(url: "https://github.com/g-cqd/AemiMCP.git", from: "0.1.7"),
        .package(url: "https://github.com/g-cqd/AemiSearch.git", from: "0.2.6"),
        .package(url: "https://github.com/g-cqd/AemiHTML.git", from: "0.1.5"),
        .package(url: "https://github.com/g-cqd/AemiMarkdown.git", from: "0.3.2"),
        .package(url: "https://github.com/g-cqd/AemiRegex.git", from: "0.1.2"),
        .package(url: "https://github.com/g-cqd/AemiHMMML.git", from: "0.1.5"),
        .package(url: "https://github.com/g-cqd/AemiProtobuf.git", from: "0.1.5"),
        .package(url: "https://github.com/g-cqd/AemiURL.git", from: "0.1.3"),
        .package(url: "https://github.com/g-cqd/AemiHTTP.git", from: "0.1.19"),
        .package(url: "https://github.com/g-cqd/AnalyzerKit.git", revision: "114dee7636bc44b45cecabaf2dd0b7f8a6c074ac"),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
        .package(url: "https://github.com/g-cqd/Abysm.git", from: "0.1.3"),
        .package(url: "https://github.com/g-cqd/Obfuscation.git", from: "0.1.2"),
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
        strictTarget("AppleDocsKernels", ["CAppleDocsKernels"]),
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
        strictTarget(
            "AppleDocsSearch",
            [
                "AppleDocsCore", "AppleDocsKernels", "AppleDocsStorage",
                .product(name: "AemiSearch", package: "AemiSearch"),
                .product(name: "AemiVector", package: "AemiSearch"),
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ]
        ),
        strictTarget(
            "AppleDocsOutput",
            [
                "AppleDocsCore", .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ]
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
        strictTarget(
            "AppleDocsSetup",
            [
                "AppleDocsCore", "AppleDocsStorage",
                .product(name: "AemiDigest", package: "Aemi"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system")
            ]
        ),
        strictTarget(
            "AppleDocsSetupDarwin",
            [
                "AppleDocsCore", "AppleDocsSetup", "AppleDocsStorage",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "HTTPDeflate", package: "AemiHTTP"),
                .product(name: "Abysm", package: "Abysm", condition: .when(platforms: [.macOS])),
                .product(name: "Obfuscation", package: "Obfuscation", condition: .when(platforms: [.macOS]))
            ]
        ),
        strictTarget(
            "AppleDocsExtensions",
            [
                "AppleDocsContent", "AppleDocsCore", "AppleDocsStorage",
                .product(name: "AemiJSONCore", package: "AemiJSON"), .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "ProjectModel", package: "AnalyzerKit"),
                .product(name: "SourceCorpus", package: "AnalyzerKit"),
                .product(name: "SymbolFacts", package: "AnalyzerKit"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax")
            ]
        ),
        strictTarget(
            "AppleDocsCommands",
            [
                "AppleDocsContent", "AppleDocsCore", "AppleDocsExtensions", "AppleDocsOutput",
                "AppleDocsSearch", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsStorage",
                .product(name: "AemiHTTP", package: "AemiHTTP"), .product(name: "HTTPClient", package: "AemiHTTP"),
                .product(name: "HTTPCore", package: "AemiHTTP"), .product(name: "HTTPQUIC", package: "AemiHTTP"),
                .product(name: "HTTPTLS", package: "AemiHTTP"), .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ]
        ),
        .target(
            name: "AppleDocsMCP",
            dependencies: [
                "AppleDocsCommands", "AppleDocsContent", "AppleDocsCore", "AppleDocsOutput", "AppleDocsSearch",
                "AppleDocsSetup", "AppleDocsStorage",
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
                "AppleDocsCommands", "AppleDocsCore", "AppleDocsExtensions", "AppleDocsMCP", "AppleDocsOutput",
                "AppleDocsPipeline",
                "AppleDocsSearch", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsSources",
                "AppleDocsStorage", "AppleDocsWeb",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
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
        strictTest("AppleDocsQualityTests", ["AppleDocsTestSupport"]),
        strictTest(
            "AppleDocsCoreTests",
            [
                "AppleDocsCore", "AppleDocsOutput", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsStorage"
            ]
        ),
        strictTest("AppleDocsStorageTests", ["AppleDocsCore", "AppleDocsStorage"]),
        strictTest(
            "AppleDocsSearchTests",
            [
                "AppleDocsCore", "AppleDocsSearch", "AppleDocsStorage",
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiSearch", package: "AemiSearch"), .product(name: "AemiVector", package: "AemiSearch")
            ]
        ),
        strictTest(
            "AppleDocsMCPTests",
            [
                "AppleDocsCommands", "AppleDocsCore", "AppleDocsMCP", "AppleDocsOutput", "AppleDocsSearch",
                "AppleDocsStorage", .product(name: "AemiHTTP", package: "AemiHTTP"),
                .product(name: "AemiJSONCore", package: "AemiJSON"), .product(name: "AemiJSONRPC", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ]
        ),
        strictTest(
            "AppleDocsSetupTests",
            [
                "AppleDocsCommands", "AppleDocsContent", "AppleDocsCore", "AppleDocsOutput", "AppleDocsPipeline",
                "AppleDocsSearch", "AppleDocsSetup", "AppleDocsSetupDarwin", "AppleDocsSources", "AppleDocsStorage"
            ]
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
        strictTest(
            "AppleDocsWebTests",
            [
                "AppleDocsCommands", "AppleDocsContent", "AppleDocsCore", "AppleDocsStorage", "AppleDocsWeb",
                .product(name: "AemiHTTP", package: "AemiHTTP"), .product(name: "AemiJSONCore", package: "AemiJSON")
            ]
        ),
        strictTest(
            "AppleDocsExtensionsTests",
            [
                "AppleDocsCommands", "AppleDocsCore", "AppleDocsExtensions", "AppleDocsMCP", "AppleDocsStorage",
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections")
            ]
        )
    ]
)

for t in package.targets
where [
    "AppleDocsCommands", "AppleDocsMCP", "AppleDocsMCPTests", "AppleDocsSetupDarwin", "AppleDocsSetupTests",
    "AppleDocsSources", "AppleDocsStorage", "AppleDocsWeb"
]
.contains(t.name) {
    if !t.dependencies.contains(where: {
        if case .productItem(name: "AemiKernel", _, _, _) = $0 { true } else { false }
    }) {
        t.dependencies.append(.product(name: "AemiKernel", package: "Aemi"))
    }
}
