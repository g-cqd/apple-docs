import AppleDocsContent
import AppleDocsCore
import Testing

@testable import AppleDocsWeb

@Suite("Generalized Markdown Recovery, Ordered Lists & Catalog Descriptions")
struct WebMarkdownRecoveryTests {
    @Test("expands collapsed ref-link lists, GFM tables, and cross-section ref definitions (SE-0564 pattern)")
    func recoversCollapsedEvolutionMarkdown() {
        let topList = """
            - [SE-0300: Continuations for interfacing async tasks with synchronous code][SE-0300] - [SE-0392: Custom Actor Executors][SE-0392] - [SE-0417: Task Executor Preference][SE-0417] - [SE-0462: Task Priority Escalation APIs][SE-0462] - [SE-0528: Continuation - Safe and Performant Async Continuations][SE-0528]
            """
        let tableSection = """
            The three variants mirror the existing runSynchronously methods on ExecutorJob:

            | Continuation | ExecutorJob | | --------------------------------------------------------- | ------------------------------------------------- | | resumeSynchronously(returning:isolatedTo:taskExecutor:) | runSynchronously(isolatedTo:taskExecutor:) | | resumeSynchronously(returning:isolatedTo:) | runSynchronously(on: UnownedSerialExecutor) | | resumeSynchronously(returning:on:) | runSynchronously(on: UnownedTaskExecutor) |
            """
        let tailSection = """
            Naming the wait half ContinuationAwaiter

            [SE-0300]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0300-continuation.md [SE-0392]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0392-custom-actor-executors.md [SE-0417]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0417-task-executor-preference.md [SE-0462]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0462-task-priority-escalation-apis.md [SE-0528]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0528-noncopyable-continuation.md
            """

        let refDefs = WebMarkdownBlockRenderer.extractReferenceDefinitions(from: [topList, tableSection, tailSection])
        let ctx = WebMarkdownBlockRenderer.Context(
            documentKey: "swift-evolution/0564-split-continuations",
            referenceDefinitions: refDefs
        )

        let listHTML = WebMarkdownBlockRenderer.render(topList, context: ctx)
        #expect(listHTML.contains("<ul>"))
        #expect(
            listHTML.contains("https://github.com/swiftlang/swift-evolution/blob/main/proposals/0300-continuation.md")
        )
        #expect(
            listHTML.contains(
                "https://github.com/swiftlang/swift-evolution/blob/main/proposals/0528-noncopyable-continuation.md"
            )
        )
        #expect(!listHTML.contains("[SE-0300]"))

        let tableHTML = WebMarkdownBlockRenderer.render(tableSection, context: ctx)
        #expect(tableHTML.contains("<table>"))
        #expect(tableHTML.contains("<th scope=\"col\">Continuation</th>"))
        #expect(tableHTML.contains("<td>resumeSynchronously(returning:on:)</td>"))
        #expect(!tableHTML.contains("| ---"))

        let tailHTML = WebMarkdownBlockRenderer.render(tailSection, context: ctx)
        #expect(tailHTML.contains("Naming the wait half ContinuationAwaiter"))
        #expect(!tailHTML.contains("[SE-0300]:"))
    }

    @Test("preserves <ol start=\"N\"> on interrupted ordered lists (Swift Book Statements pattern)")
    func preservesOrderedListStartAttribute() {
        let md = """
            A `while` statement is executed as follows:

            1. The condition is evaluated.

            If `true`, execution continues to step 2. If `false`, the program is finished executing the `while` statement.

            2. The program executes the statements, and execution returns to step 1.
            """
        let html = WebMarkdownBlockRenderer.render(md)
        #expect(html.contains("<ol><li>The condition is evaluated.</li></ol>"))
        #expect(
            html.contains(
                "<ol start=\"2\"><li>The program executes the statements, and execution returns to step 1.</li></ol>"
            )
        )
    }

    @Test("strips HTML comments and renders clean inline Markdown in catalog descriptions (swift-org pattern)")
    func sanitizesAndRendersCatalogDescriptions() {
        #expect(WebMarkdownBlockRenderer.renderInlineCatalogSummary("<!-- Hero Section -->").isEmpty)
        #expect(WebMarkdownBlockRenderer.renderInlineCatalogSummary("<!-- -->").isEmpty)
        #expect(MarkdownSanitizer.extractPlainAbstract("<!-- Hero Section -->") == nil)

        let rendered = WebMarkdownBlockRenderer.renderInlineCatalogSummary(
            "**Diversity in Swift** uses `async` and [links](https://swift.org)."
        )
        #expect(rendered.contains("<strong>Diversity in Swift</strong>"))
        #expect(rendered.contains("<code>async</code>"))
        #expect(!rendered.contains("<a "))

        let plain = MarkdownSanitizer.extractPlainAbstract(
            "<!-- Hero --> **Diversity in Swift** uses `async` and [links](https://swift.org)."
        )
        #expect(plain == "Diversity in Swift uses async and links.")
    }

    @Test("MarkdownDocumentConverter & HTMLDocumentConverter skip HTML comments when picking abstracts")
    func ingestionConvertersSkipHTMLComments() throws {
        let md = """
            # How we work

            <!-- Hero Section -->

            Swift is developed in the open by a **global** community.
            """
        let doc = MarkdownDocumentConverter.convert(
            markdown: Array(md.utf8),
            key: try DocumentKey("swift-org/community/how-we-work"),
            sourceType: .swiftOrg,
            fallbackTitle: "How we work"
        )
        #expect(doc.document.abstractText == "Swift is developed in the open by a global community.")

        let html =
            "<html><head><title>How we work</title><meta name=\"description\" content=\"<!-- Hero Section -->\"></head><body><main><h1>How we work</h1><!-- Hero Section --><p>Open governance model.</p></main></body></html>"
        let hdoc = HTMLDocumentConverter.convert(
            html: Array(html.utf8),
            key: try DocumentKey("swift-org/community/how-we-work"),
            sourceType: .swiftOrg,
            fallbackTitle: "How we work"
        )
        #expect(hdoc.document.abstractText == "Open governance model.")
    }

    @Test("MarkdownDocumentConverter preserves CommonMark link reference definitions & detects missing SE links")
    func preservesReferenceDefinitionsAtIngestion() throws {
        let md = """
            # Split Continuations

            See [SE-0300: Continuations][SE-0300] and [SE-0528].

            ## Alternatives

            Details here.

            [SE-0300]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0300-continuation.md
            [SE-0528]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0528-noncopyable-continuation.md
            """
        let converted = MarkdownDocumentConverter.convert(
            markdown: Array(md.utf8),
            key: try DocumentKey("swift-evolution/0564-split-continuations"),
            sourceType: .swiftEvolution,
            fallbackTitle: "Split Continuations"
        )
        let texts = converted.sections.compactMap(\.contentText)
        let defs = MarkdownSanitizer.extractReferenceDefinitions(from: texts)
        #expect(
            defs.contains(
                "[SE-0300]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0300-continuation.md"
            )
        )
        #expect(
            defs.contains(
                "[SE-0528]: https://github.com/swiftlang/swift-evolution/blob/main/proposals/0528-noncopyable-continuation.md"
            )
        )
        #expect(MarkdownSanitizer.unresolvedSEProposalNumbers(in: texts, existingDefinitions: defs).isEmpty)

        let missing = MarkdownSanitizer.unresolvedSEProposalNumbers(
            in: ["- [SE-0300: Continuations][SE-0300]", "Introduced in [SE-0462] and [SE-0528]."],
            existingDefinitions: ""
        )
        #expect(missing == ["0300", "0462", "0528"])
    }
}
