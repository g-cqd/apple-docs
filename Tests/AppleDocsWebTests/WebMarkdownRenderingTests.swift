import AppleDocsWeb
import Testing

@Suite("AemiMarkdown + AemiLexers Web Rendering")
struct WebMarkdownRenderingTests {
    @Test("highlights code with AemiLexers and renders Swift Book & Apple Archive Markdown cleanly")
    func highlightingAndCorpusMarkdown() {
        let highlighted = WebCodeHighlighter.renderCodeBlock(
            #"@MainActor struct Demo: View { let s = "hi" }"#,
            language: "swift"
        )
        #expect(highlighted.contains(#"<pre class="shiki"><code class="language-swift">"#))
        #expect(highlighted.contains(#"<span class="hl-k">struct</span>"#))
        #expect(highlighted.contains(#"<span class="hl-s">&quot;hi&quot;</span>"#))
        #expect(!highlighted.contains("style="))

        let swiftBookMD = """
            <!--
            - test: `sample`
            ```swift
            let hidden = 1
            ```
            -->

            > Note: See <doc:TheBasics#Type-Safety-and-Type-Inference> and [`assert(_:)`](https://developer.apple.com/documentation/swift/assert).
            >
            > ```swift
            > let x = <#value#>
            > ```
            """
        let renderedMD = WebHTMLRenderer.renderMarkdownFragment(swiftBookMD)
        #expect(!renderedMD.contains("hidden"))
        #expect(!renderedMD.contains("&lt;!--"))
        #expect(renderedMD.contains("<aside><p><strong>Note:</strong></p>"))
        #expect(renderedMD.contains("The Basics — Type Safety and Type Inference"))
        #expect(
            renderedMD.contains(
                #"<a href="https://developer.apple.com/documentation/swift/assert" rel="noopener noreferrer"><code>assert(_:)</code></a>"#
            )
        )
        #expect(renderedMD.contains(#"<span class="placeholder">value</span>"#))
        #expect(renderedMD.contains(#"<span class="hl-k">let</span>"#))

        let archiveMD =
            "- *[Core Animation](../../../../Cocoa/CoreAnimation/Intro.html)* describes it&nbsp;well.\n\n<p align=\"center\"><img src=\"https://example.com/logo.svg\"></p>"
        let archiveHTML = WebHTMLRenderer.renderMarkdownFragment(archiveMD)
        #expect(archiveHTML.contains("<em>"))
        #expect(!archiveHTML.contains("&amp;nbsp;"))
        #expect(!archiveHTML.contains("&lt;p align="))

        // Cross-section reference link definitions (SE-0486 style), diff highlighting, and @@FENCE cleanup
        let diffHTML = WebCodeHighlighter.renderCodeBlock("+added\n-removed\n@@ -1,2 +1,2 @@", language: "diff")
        #expect(diffHTML.contains(#"<span class="hl-g">+added</span>"#))
        #expect(diffHTML.contains(#"<span class="hl-s">-removed</span>"#))
        let legacyFence = WebHTMLRenderer.renderMarkdownFragment("Example: @@FENCE swift build @@/FENCE done.")
        #expect(legacyFence.contains("<code>swift build</code>") && !legacyFence.contains("@@FENCE"))
    }
}
