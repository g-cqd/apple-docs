import AppleDocsContent
import AppleDocsCore
import Foundation
import SymbolFacts

extension SwiftSymbolIndexer {
    static func convertDeclaration(
        _ decl: Declaration,
        key: DocumentKey,
        scopeChain: [String],
        relativePath: String,
        moduleDisplayName: String
    ) -> ConvertedDocument {
        let qualifiedTitle = scopeChain.isEmpty ? decl.name : (scopeChain + [decl.name]).joined(separator: ".")
        let signature = renderSignature(decl)
        let cleanedDoc = decl.documentation.map(cleanDocComment)
        let sections = buildSections(
            decl: decl,
            signature: signature,
            cleanedDoc: cleanedDoc,
            relativePath: relativePath,
            moduleDisplayName: moduleDisplayName
        )
        let depth = key.rawValue.split(separator: "/", omittingEmptySubsequences: false).count - 1
        let record = DocumentRecord(
            key: key,
            sourceType: .packages,
            title: qualifiedTitle,
            kind: "symbol",
            role: "symbol",
            roleHeading: roleHeading(for: decl.kind),
            framework: key.rootSlug,
            language: "swift",
            abstractText: cleanedDoc.flatMap(firstParagraph),
            declarationText: signature,
            headings: sections.compactMap(\.heading).joined(separator: " "),
            urlDepth: depth
        )
        return ConvertedDocument(document: record, sections: sections)
    }

    private static func buildSections(
        decl: Declaration,
        signature: String,
        cleanedDoc: String?,
        relativePath: String,
        moduleDisplayName: String
    ) -> [DocumentSectionRecord] {
        var sections: [DocumentSectionRecord] = []
        sections.append(
            DocumentSectionRecord(
                sectionKind: "declarations",
                heading: "Declaration",
                contentText: "```swift\n\(signature)\n```",
                sortOrder: 0
            )
        )
        if let doc = cleanedDoc, !doc.isEmpty {
            sections.append(
                DocumentSectionRecord(
                    sectionKind: "content",
                    heading: "Discussion",
                    contentText: doc,
                    sortOrder: sections.count
                )
            )
        }
        if !decl.conformances.isEmpty {
            let list = decl.conformances.map { "- `\($0)`" }.joined(separator: "\n")
            sections.append(
                DocumentSectionRecord(
                    sectionKind: "relationships",
                    heading: "Conforms To",
                    contentText: list,
                    sortOrder: sections.count
                )
            )
        }
        sections.append(
            DocumentSectionRecord(
                sectionKind: "content",
                heading: "Source",
                contentText: "Module: `\(moduleDisplayName)` · Source: `\(relativePath):\(decl.location.line)`",
                sortOrder: sections.count
            )
        )
        return sections
    }

    static func renderSignature(_ decl: Declaration) -> String {
        var parts = modifierTokens(for: decl)
        let keyword = keywordForKind(decl.kind)
        if !keyword.isEmpty { parts.append(keyword) }
        parts.append(declarationHead(for: decl))
        return parts.joined(separator: " ")
    }

    private static func modifierTokens(for decl: Declaration) -> [String] {
        var parts: [String] = []
        if decl.accessLevel != .internal { parts.append(decl.accessLevel.rawValue) }
        let ordered: [(DeclarationModifiers, String)] = [
            (.final, "final"), (.static, "static"), (.class, "class"),
            (.mutating, "mutating"), (.nonisolated, "nonisolated")
        ]
        for (flag, token) in ordered where decl.modifiers.contains(flag) {
            parts.append(token)
        }
        return parts
    }

    private static func declarationHead(for decl: Declaration) -> String {
        var head = decl.name
        if !decl.genericParameters.isEmpty {
            head += "<\(decl.genericParameters.joined(separator: ", "))>"
        }
        if let sig = decl.signature {
            head += formatFunctionSignature(sig)
        } else if let typeAnnotation = decl.typeAnnotation, !typeAnnotation.isEmpty {
            head += ": \(typeAnnotation)"
        }
        if !decl.conformances.isEmpty {
            head += ": \(decl.conformances.joined(separator: ", "))"
        }
        return head
    }

    private static func formatFunctionSignature(_ sig: FunctionSignature) -> String {
        let params = sig.parameters
            .map { param -> String in
                let labelPart = param.label.map { $0 == param.name ? $0 : "\($0) \(param.name)" } ?? "_ \(param.name)"
                let typePart = param.isInout ? "inout \(param.type)" : param.type
                return "\(labelPart): \(typePart)"
            }
            .joined(separator: ", ")
        var out = "(\(params))"
        if sig.isAsync { out += " async" }
        if sig.isThrowing { out += " throws" }
        if let ret = sig.returnType, !ret.isEmpty { out += " -> \(ret)" }
        return out
    }

    private static func keywordForKind(_ kind: DeclarationKind) -> String {
        switch kind {
            case .class: "class"
            case .struct: "struct"
            case .enum: "enum"
            case .protocol: "protocol"
            case .actor: "actor"
            case .typealias: "typealias"
            case .associatedtype: "associatedtype"
            case .function, .method, .operator: "func"
            case .variable: "var"
            case .constant: "let"
            case .subscript: "subscript"
            case .enumCase: "case"
            case .macro: "macro"
            default: ""
        }
    }

    private static func roleHeading(for kind: DeclarationKind) -> String {
        switch kind {
            case .class: "Class"
            case .struct: "Structure"
            case .enum: "Enumeration"
            case .protocol: "Protocol"
            case .actor: "Actor"
            case .typealias: "Type Alias"
            case .associatedtype: "Associated Type"
            case .function: "Function"
            case .method: "Instance Method"
            case .initializer: "Initializer"
            case .variable, .constant: "Instance Property"
            case .subscript: "Instance Subscript"
            case .operator: "Operator"
            case .enumCase: "Case"
            case .macro: "Macro"
            default: "Symbol"
        }
    }

    private static func cleanDocComment(_ raw: String) -> String {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                var s = String(line).trimmingCharacters(in: .whitespaces)
                if s.hasPrefix("///") {
                    s = String(s.dropFirst(3))
                    if s.hasPrefix(" ") { s.removeFirst() }
                } else if s.hasPrefix("/**") {
                    s = String(s.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                } else if s.hasPrefix("*/") {
                    s = ""
                } else if s.hasPrefix("*") {
                    s = String(s.dropFirst(1))
                    if s.hasPrefix(" ") { s.removeFirst() }
                }
                if s.hasSuffix("*/") {
                    s = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces)
                }
                return s
            }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstParagraph(_ markdown: String) -> String? {
        for chunk in markdown.components(separatedBy: "\n\n") {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("```") {
                return MarkdownSanitizer.extractPlainAbstract(trimmed)
            }
        }
        return nil
    }
}
