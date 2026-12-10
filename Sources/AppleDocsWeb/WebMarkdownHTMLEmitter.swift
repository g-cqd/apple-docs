import AemiMarkdown
import AppleDocsCore
import Foundation

/// Non-recursive event walker turning `AemiMarkdown.MarkdownDocument` into safe, styled HTML.
struct WebMarkdownHTMLEmitter {
    let document: MarkdownDocument
    let context: WebMarkdownBlockRenderer.Context
    let inlineOnly: Bool

    var out = ""
    var stack: [MarkdownNode] = []
    var codeInfo: String?
    var codeLines: [String] = []
    var inCodeBlock = false
    var inHTMLBlock = false
    var pendingLink: (destination: String, title: String?)?
    var linkOpenStack: [Bool] = []
    var images: [(destination: String, title: String?, alt: String)] = []
    var imageDepth = 0
    var tableBodyOpen = false
    var pendingOrderedList = false
    var blockquoteIsAsideStack: [Bool] = []
    var awaitingAsideCheck = false

    init(
        document: MarkdownDocument,
        context: WebMarkdownBlockRenderer.Context,
        inlineOnly: Bool = false
    ) {
        self.document = document
        self.context = context
        self.inlineOnly = inlineOnly
    }

    mutating func render() -> String {
        out.reserveCapacity(document.source.count + 256)
        for event in document.events {
            if !images.isEmpty {
                handleImageEvent(event)
                continue
            }
            switch event {
                case .enter(let node): enter(node)
                case .exit(let node): exit(node)
                case .leaf(let node): leaf(node)
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parentIsTightList: Bool {
        guard stack.count >= 2, stack[stack.count - 1].kind == .listItem, stack[stack.count - 2].kind == .list else {
            return false
        }
        return ListFlags(rawValue: stack[stack.count - 2].payload).contains(.tight)
    }

    private mutating func flushPendingOrderedList() {
        if pendingOrderedList {
            out += "<ol>"
            pendingOrderedList = false
        }
    }

    private mutating func enter(_ node: MarkdownNode) {
        flushPendingOrderedList()
        flushPendingLink(for: .enter(node))
        switch node.kind {
            case .paragraph:
                if !inlineOnly, !parentIsTightList { out += "<p>" }
            case .heading:
                out += "<h\(min(6, max(3, node.payload)))>"
            case .blockQuote:
                awaitingAsideCheck = true
                blockquoteIsAsideStack.append(false)
                out += "<blockquote>"
            case .list:
                if ListFlags(rawValue: node.payload).contains(.ordered) {
                    pendingOrderedList = true
                } else {
                    out += "<ul>"
                }
            case .listItem:
                out += "<li>"
            case .codeBlock:
                inCodeBlock = true
                codeInfo = nil
                codeLines.removeAll(keepingCapacity: true)
            case .htmlBlock:
                inHTMLBlock = true
            case .emphasis: out += "<em>"
            case .strong: out += "<strong>"
            case .strikethrough: out += "<del>"
            case .codeSpan: out += "<code>"
            case .link: pendingLink = ("", nil)
            case .image:
                images.append(("", nil, ""))
                imageDepth = 1
            case .table:
                out += "<div class=\"table-wrapper\" tabindex=\"0\" role=\"region\" aria-label=\"Data table\"><table>"
            case .tableRow:
                if node.payload == 1 {
                    out += "<thead><tr>"
                } else {
                    if !tableBodyOpen {
                        out += "<tbody>"
                        tableBodyOpen = true
                    }
                    out += "<tr>"
                }
            case .tableCell:
                let tag = stack.last?.payload == 1 ? "th" : "td"
                out += tag == "th" ? "<th scope=\"col\">" : "<td>"
            default: break
        }
        stack.append(node)
    }

    private mutating func exit(_ node: MarkdownNode) {
        flushPendingOrderedList()
        flushPendingLink(for: .exit(node))
        if !stack.isEmpty { stack.removeLast() }
        switch node.kind {
            case .paragraph:
                if !inlineOnly, !parentIsTightList { out += "</p>\n" }
            case .heading:
                out += "</h\(min(6, max(3, node.payload)))>\n"
            case .blockQuote:
                awaitingAsideCheck = false
                let isAside = blockquoteIsAsideStack.popLast() ?? false
                out += isAside ? "</aside>\n" : "</blockquote>\n"
            case .list:
                out += ListFlags(rawValue: node.payload).contains(.ordered) ? "</ol>\n" : "</ul>\n"
            case .listItem: out += "</li>"
            case .codeBlock:
                inCodeBlock = false
                emitHighlightedCodeBlock()
            case .htmlBlock: inHTMLBlock = false
            case .emphasis: out += "</em>"
            case .strong: out += "</strong>"
            case .strikethrough: out += "</del>"
            case .codeSpan: out += "</code>"
            case .link, .autolink:
                if linkOpenStack.popLast() == true { out += "</a>" }
            case .tableRow:
                out += node.payload == 1 ? "</tr></thead>" : "</tr>"
            case .tableCell:
                out += stack.last?.payload == 1 ? "</th>" : "</td>"
            case .table:
                if tableBodyOpen { out += "</tbody>" }
                tableBodyOpen = false
                out += "</table></div>\n"
            default: break
        }
    }

    private mutating func leaf(_ node: MarkdownNode) {
        if node.kind == .listStart {
            if pendingOrderedList {
                out += node.value != 1 ? "<ol start=\"\(node.value)\">" : "<ol>"
                pendingOrderedList = false
            }
            return
        }
        flushPendingOrderedList()
        flushPendingLink(for: .leaf(node))
        let parent = stack.last?.kind
        switch node.kind {
            case .text:
                if parent == .autolink {
                    emitAutolink(node)
                    return
                }
                emitTextLeaf(String(decoding: document.source[node.range], as: UTF8.self), parent: parent)
            case .entity:
                out += WebHTMLRenderer.escapeHTML(String(decoding: document.decode(node.range), as: UTF8.self))
            case .htmlInline:
                emitSanitizedInlineHTML(String(decoding: document.source[node.range], as: UTF8.self))
            case .softBreak: out += " "
            case .hardBreak: out += "<br>"
            case .thematicBreak: out += "<hr>\n"
            case .infoString:
                let decoded = String(decoding: document.decode(node.range), as: UTF8.self)
                codeInfo = decoded.split(whereSeparator: \.isWhitespace).first.map(String.init)
            case .codeLine:
                let line = String(decoding: document.source[node.range], as: UTF8.self)
                if inHTMLBlock {
                    emitSanitizedHTMLBlockLine(line)
                } else if inCodeBlock {
                    codeLines.append(line)
                }
            case .virtualSpaces:
                if inCodeBlock {
                    let spaces = String(repeating: " ", count: node.value)
                    if codeLines.isEmpty { codeLines.append(spaces) } else { codeLines[codeLines.count - 1] += spaces }
                }
            case .taskMarker:
                out +=
                    node.payload == 1
                    ? "<input type=\"checkbox\" checked disabled> " : "<input type=\"checkbox\" disabled> "
            case .linkDestination:
                pendingLink?.destination = String(decoding: document.decode(node.range), as: UTF8.self)
            case .linkTitle:
                pendingLink?.title = String(decoding: document.decode(node.range), as: UTF8.self)
            default: break
        }
    }
}
