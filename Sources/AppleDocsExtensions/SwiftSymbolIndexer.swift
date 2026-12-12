public import AppleDocsContent
import AppleDocsCore
import Foundation
import SwiftParser
import SwiftSyntax
import SymbolFacts

/// Build-free Swift source declaration & doc-comment indexer powered by `AnalyzerKit.SymbolFacts`
/// and `SwiftParser`. Converts public/package (and optionally internal) declarations into canonical
/// ``ConvertedDocument`` entries ready for `CorpusSchemaV1` storage & FTS5 search.
public enum SwiftSymbolIndexer: Sendable {
    /// Parses one Swift file's UTF-8 source text and produces normalized documentation records.
    public static func index(
        source: String,
        relativePath: String,
        moduleSlug: String,
        moduleDisplayName: String,
        includeInternal: Bool
    ) -> [ConvertedDocument] {
        let tree = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: relativePath, tree: tree)
        let facts = FileSymbolFacts.collect(tree: tree, file: relativePath, converter: converter)
        let scopesByID = Dictionary(uniqueKeysWithValues: facts.scopes.map { ($0.id, $0) })
        let minAccess: AccessLevel = includeInternal ? .internal : .package

        var seenKeys: Set<String> = []
        var documents: [ConvertedDocument] = []

        for decl in facts.declarations where shouldIndex(decl, minimumAccess: minAccess, scopes: scopesByID) {
            let scopeChain = enclosingTypeChain(for: decl.scope, in: scopesByID)
            guard let key = makeDocumentKey(moduleSlug: moduleSlug, scopeChain: scopeChain, decl: decl) else {
                continue
            }
            guard seenKeys.insert(key.rawValue).inserted else { continue }
            documents.append(
                convertDeclaration(
                    decl,
                    key: key,
                    scopeChain: scopeChain,
                    relativePath: relativePath,
                    moduleDisplayName: moduleDisplayName
                )
            )
        }
        return documents
    }

    private static func shouldIndex(
        _ decl: Declaration,
        minimumAccess: AccessLevel,
        scopes: [ScopeID: Scope]
    ) -> Bool {
        guard isIndexableKind(decl.kind), !isInsideFunctionBody(decl.scope, in: scopes) else {
            return false
        }
        if decl.accessLevel >= minimumAccess {
            return true
        }
        if let parent = scopes[decl.scope], parent.kind == .protocol || parent.kind == .enum {
            return decl.accessLevel >= .internal && minimumAccess <= .package
        }
        return false
    }

    private static func isIndexableKind(_ kind: DeclarationKind) -> Bool {
        switch kind {
            case .parameter, .import, .deinitializer, .topLevelCode, .extension: false
            default: true
        }
    }

    private static func isInsideFunctionBody(_ scopeID: ScopeID, in scopes: [ScopeID: Scope]) -> Bool {
        var cursor: ScopeID? = scopeID
        while let id = cursor, let scope = scopes[id] {
            guard scope.kind == .global || scope.kind.isTypeScope else {
                return true
            }
            cursor = scope.parent
        }
        return false
    }

    private static func enclosingTypeChain(for scopeID: ScopeID, in scopes: [ScopeID: Scope]) -> [String] {
        var names: [String] = []
        var cursor: ScopeID? = scopeID
        while let id = cursor, let scope = scopes[id] {
            if scope.kind.isTypeScope, let name = scope.name, !name.isEmpty {
                names.append(name)
            }
            cursor = scope.parent
        }
        return names.reversed()
    }

    private static func makeDocumentKey(
        moduleSlug: String,
        scopeChain: [String],
        decl: Declaration
    ) -> DocumentKey? {
        var segments = [slugSegment(moduleSlug)]
        for parent in scopeChain {
            let seg = slugSegment(parent)
            if !seg.isEmpty { segments.append(seg) }
        }
        let leaf: String
        if let sig = decl.signature, !sig.parameters.isEmpty {
            let labels = sig.parameters.map { ($0.label ?? "_").lowercased() }.joined(separator: ":")
            leaf = slugSegment("\(decl.name)(\(labels):)")
        } else {
            leaf = slugSegment(decl.name)
        }
        guard !leaf.isEmpty else { return nil }
        segments.append(leaf)
        return try? DocumentKey(segments.joined(separator: "/"))
    }

    private static func slugSegment(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased() {
            if ch.isASCII
                && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "(" || ch == ")" || ch == ":"
                    || ch == ".")
            {
                out.append(ch)
            } else if ch == " " {
                out.append("-")
            }
        }
        return out
    }
}
