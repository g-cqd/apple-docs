import Foundation

#if os(macOS)
    /// Version-adaptive `.swiftinterface` and worker templates for ``DarwinSFSymbolCodepointStamper``.
    extension DarwinSFSymbolCodepointStamper {
        static func stageInterfaces(in stage: URL, layout: AppLayout) throws {
            let fm = FileManager.default
            #if arch(arm64)
                let arch = "arm64-apple-macos"
            #else
                let arch = "x86_64-apple-macos"
            #endif
            let sharedMod = stage.appendingPathComponent("SFSymbolsShared.swiftmodule", isDirectory: true)
            let glyphsMod = stage.appendingPathComponent("CoreGlyphsLib.swiftmodule", isDirectory: true)
            let sharedFW = stage.appendingPathComponent("SFSymbolsShared.framework", isDirectory: true)
            let glyphsFW = stage.appendingPathComponent("CoreGlyphsLib.framework", isDirectory: true)
            for dir in [sharedMod, glyphsMod, sharedFW, glyphsFW] {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try Data(sfSymbolsSharedInterface(major: layout.majorVersion).utf8)
                .write(to: sharedMod.appendingPathComponent("\(arch).swiftinterface"))
            try Data(coreGlyphsLibInterface.utf8)
                .write(to: glyphsMod.appendingPathComponent("\(arch).swiftinterface"))
            try fm.createSymbolicLink(
                atPath: sharedFW.appendingPathComponent("SFSymbolsShared").path,
                withDestinationPath: layout.sharedBinary
            )
            try fm.createSymbolicLink(
                atPath: glyphsFW.appendingPathComponent("CoreGlyphsLib").path,
                withDestinationPath: layout.glyphsBinary
            )
        }

        static func sfSymbolsSharedInterface(major: Int) -> String {
            let providerInit =
                major >= 27
                ? "  public init(url: Foundation.URL, supportsScales: Swift.Bool)"
                : "  public init(url: Foundation.URL)"
            let puaGetter = major >= 27 ? "" : "  public var pua: Swift.Unicode.Scalar { get }\n"
            let metaInit =
                major >= 8
                ? """
                    public init(
                      fontTableDecryptor: @escaping (CoreText.CTFont, Swift.UInt32) -> Foundation.Data?,
                      customCSVData: Foundation.Data?,
                      additionalCSVColumns: [Swift.String]?,
                      metadataDirectory: Foundation.URL?,
                      enhancedKeywordsURL: Foundation.URL?
                    )
                """
                : """
                    public init(
                      fontTableDecryptor: ((CoreText.CTFont, Swift.UInt32) -> Foundation.Data?)?,
                      customCSVData: Foundation.Data?,
                      additionalCSVColumns: [Swift.String]?,
                      metadataDirectory: Foundation.URL?
                    )
                """
            return """
                // swift-interface-format-version: 1.0
                // swift-compiler-version: Apple Swift version 5.10
                // swift-module-flags: -target arm64-apple-macos14.0 -enable-library-evolution -module-name SFSymbolsShared
                import CoreText
                import Foundation
                import Swift

                public protocol SymbolFontProvider {}

                public struct VariableSymbolFontProvider : SFSymbolsShared.SymbolFontProvider {
                \(providerInit)
                }

                public struct SymbolMetadata {
                  public var name: Swift.String { get }
                  public var privateScalar: Swift.Unicode.Scalar? { get }
                  public var publicScalars: [Swift.Unicode.Scalar] { get }
                }

                public struct FontSymbol {
                \(puaGetter)  public var metadata: SFSymbolsShared.SymbolMetadata? { get }
                }

                final public class SymbolFontReader {
                  public struct MetadataReadingOptions {
                \(metaInit)
                  }
                  public init<A>(symbolFontProvider: A, metadataReadingOptions: SFSymbolsShared.SymbolFontReader.MetadataReadingOptions) throws where A : SFSymbolsShared.SymbolFontProvider
                  final public func symbol(forSystemName: Swift.String, preferComposite: Swift.Bool) -> SFSymbolsShared.FontSymbol?
                }
                """
        }

        static let coreGlyphsLibInterface = """
            // swift-interface-format-version: 1.0
            // swift-compiler-version: Apple Swift version 5.10
            // swift-module-flags: -target arm64-apple-macos14.0 -enable-library-evolution -module-name CoreGlyphsLib
            import CoreText
            import Foundation
            import Swift

            public struct Crypton {
              public static func decryptObfuscatedFontTable(tableTag: Swift.UInt32, from: CoreText.CTFont) -> Foundation.Data?
            }
            """

        static func workerScript(major: Int) -> String {
            let providerExpr =
                major >= 27
                ? "VariableSymbolFontProvider(url: URL(fileURLWithPath: fontPath), supportsScales: true)"
                : "VariableSymbolFontProvider(url: URL(fileURLWithPath: fontPath))"
            let enhancedArg = major >= 8 ? ",\n  enhancedKeywordsURL: nil" : ""
            let cpExpr = major >= 27 ? "sym.metadata?.privateScalar?.value" : "Optional(sym.pua.value)"
            return """
                import Foundation
                import CoreText
                import SFSymbolsShared
                import CoreGlyphsLib

                let fontPath = CommandLine.arguments[1]
                let metadataDir = CommandLine.arguments[2]
                let namesPath = CommandLine.arguments[3]
                let outPath = CommandLine.arguments[4]

                let provider = \(providerExpr)
                let opts = SymbolFontReader.MetadataReadingOptions(
                  fontTableDecryptor: { font, tag in
                    Crypton.decryptObfuscatedFontTable(tableTag: tag, from: font)
                  },
                  customCSVData: nil,
                  additionalCSVColumns: nil,
                  metadataDirectory: URL(fileURLWithPath: metadataDir)\(enhancedArg)
                )
                let reader = try SymbolFontReader(symbolFontProvider: provider, metadataReadingOptions: opts)
                let names = try String(contentsOfFile: namesPath, encoding: .utf8).split(separator: "\\n")
                var lines: [String] = []
                lines.reserveCapacity(names.count)
                for raw in names {
                  let name = String(raw)
                  if let sym = reader.symbol(forSystemName: name, preferComposite: false),
                     let cp = \(cpExpr) {
                    lines.append("\\(name)\\t\\(cp)")
                  }
                }
                try Data((lines.joined(separator: "\\n") + "\\n").utf8).write(to: URL(fileURLWithPath: outPath))
                """
        }
    }
#endif
