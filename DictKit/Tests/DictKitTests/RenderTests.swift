@testable import DictKit
import Foundation
import Testing

struct RenderTests {
    private let id = DictionaryID("wikt")

    private func render(_ part: DefinitionPart) -> String {
        DefinitionRenderer.html(for: Definition(parts: [part]), dictionaryID: id)
    }

    @Test func escapesPlainText() {
        #expect(render(.plainText("a < b & c\nnext")) == "<div class=\"text\">a &lt; b &amp; c<br>next</div>")
    }

    @Test func stripsScriptsHandlersAndScriptURLs() {
        let html = render(.html("""
        <p onclick="steal()">Hi</p><script>alert(1)</script><a href="javascript:alert(1)">x</a>\
        <iframe src="https://evil.example"></iframe><meta http-equiv="refresh" content="0">
        """))
        #expect(!html.contains("script"))
        #expect(!html.contains("onclick"))
        #expect(!html.contains("iframe"))
        #expect(!html.contains("refresh"))
        #expect(html.contains("<p>Hi</p>"))
    }

    @Test func rewritesRelativeResourcesAndHeadwordLinks() {
        let html = render(.html("<img src=\"pic/a b.png\"><a href='other word'>see</a><a href=\"https://x.org\">web</a><a href=\"#top\">top</a>"))
        #expect(html.contains("src=\"ndres://wikt/pic/a b.png\""))
        #expect(html.contains("href=\"bword://other%20word\""))
        #expect(html.contains("href=\"https://x.org\""))
        #expect(html.contains("href=\"#top\""))
    }

    @Test(arguments: [
        "<me<meta>ta http-equiv=\"refresh\" content=\"0;url=bword://pwned\">",
        "Hi <link rel=\"preconnect\" href=\"http://127.0.0.1:8766/x\" ",
        "<scr<script></script>ipt>x</script>",
        "Hidden <!-- unclosed comment",
        "<plaintext>rest",
        // Text either side of a dropped tag joining into a banned one.
        "x<me</b>ta http-equiv=\"refresh\" content=\"0;url=bword://pwned\">",
        "<li</b>nk rel=\"preconnect\" href=\"http://127.0.0.1:8766/\">",
        "Hidden<!</b>-- rest",
        "<sty</b>le>section{display:none}</sty</b>le>",
    ])
    func sanitizerCatchesNestedAndUnclosedTags(markup: String) {
        for part in [DefinitionPart.html(markup), .xdxf(markup), .pango(markup)] {
            let html = render(part).lowercased()
            for banned in ["<meta", "<link", "<script", "<!--", "<plaintext", "<style"] {
                #expect(!html.contains(banned), "\(banned) in \(part)")
            }
        }
    }

    @Test func oneDictionarysMarkupStaysInItsSection() {
        #expect(render(.html("<p><i>noun</p>")) == "<div class=\"html\"><p><i>noun</i></p></div>")
        #expect(render(.html("text</div></details></section>")) == "<div class=\"html\">text</div>")
        // Endings a browser would infer are written out.
        #expect(render(.html("<ol><li>a<li>b</ol>")) == "<div class=\"html\"><ol><li>a</li><li>b</li></ol></div>")
        #expect(render(.html("<p>a<p>b")) == "<div class=\"html\"><p>a</p><p>b</p></div>")
        #expect(render(.html("<ul><li><div><li>x</ul>")) == "<div class=\"html\"><ul><li><div></div></li><li>x</li></ul></div>")
        // Nothing can close the page's elements, whatever the tag looks like.
        #expect(render(.html("a</div <>")) == "<div class=\"html\">a</div>")
        #expect(render(.html("</details <>b")) == "<div class=\"html\">b</div>")
        #expect(render(.html("<div-x></div>c")) == "<div class=\"html\">c</div>")
        #expect(render(.html("<i title=\"><div>\"></div><div style=\"position:fixed\">d"))
            == "<div class=\"html\"><i title=\"&gt;&lt;div&gt;\"><div>d</div></i></div>")
        // Shapes where a browser ends or moves elements on its own: what's written matches it.
        #expect(render(.html("<h1><section><h2><h3></section>x")) == "<div class=\"html\"><h1><section><h2></h2><h3></h3></section>x</h1></div>")
        #expect(render(.html("<table><section><table></section>x")) == "<div class=\"html\"><table></table><table>x</table></div>")
        #expect(render(.html("<li><div><td><li></li></div>x")) == "<div class=\"html\"><li><div></div></li><li></li>x</div>")
        #expect(render(.html("<li><section><ruby><li><rt></section>x")) == "<div class=\"html\"><li><section><ruby><li></li><rt></rt></ruby></section>x</li></div>")
        #expect(render(.html("<table><td><col><section><table>x")) == "<div class=\"html\"><table><td></td><col></table><table>x</table></div>")
        // A table inside the cell hides the cell from its end tag.
        #expect(render(.html("<table><tr><td><table></td>x</table></td></tr></table>")) == "<div class=\"html\"><table><tr><td><table>x</table></td></tr></table></div>")
        #expect(render(.html("<h2><section><h4><p><h2>x")) == "<div class=\"html\"><h2><section><h4><p></p></h4><h2>x</h2></section></h2></div>")
        let hidden = DefinitionRenderer.html(
            for: Definition(parts: [.html("/ab/ \u{301}<section><div>x</div></section>")]),
            dictionaryID: id,
            hidesPronunciation: true
        )
        #expect(!hidden.contains("<div class=\"html\"></"), "\(hidden)")
        #expect(!hidden.contains("/ab/") && hidden.contains("<div>x</div>"), "\(hidden)")
        #expect(render(.html("<h2><div><h6><a><a></a><h3>x")) == "<div class=\"html\"><h2><div><h6><a></a><a></a></h6><h3>x</h3></div></h2></div>")
        #expect(render(.html("<nobr>a<nobr>b")) == "<div class=\"html\"><nobr>a</nobr><nobr>b</nobr></div>")
        let wiki = render(.wikiMarkup("''x[[y''|z]]"))
        #expect(wiki.components(separatedBy: "<i>").count == wiki.components(separatedBy: "</i>").count, "\(wiki)")
        // The page's own elements keep their attributes.
        #expect(!render(.html("x<body style=\"visibility:hidden\"><html style=\"color:red\">")).contains("style"))
        #expect(render(.html("a<br>b<img src=\"x.png\">")).hasSuffix("a<br>b<img src=\"ndres://wikt/x.png\"></div>"))
    }

    /// Inputs that made a pass super-linear before.
    static let craftedMarkup: [DefinitionPart] = [
        .html(String(repeating: "<script>x", count: 20000) + String(repeating: "<!--", count: 20000)),
        .html(String(repeating: "<a", count: 50000)),
        .html(String(repeating: "<p>x", count: 50000)),
        .html(String(repeating: "[from 1754] ", count: 20000)),
        .xdxf(String(repeating: "<kref>x", count: 30000)),
        .xdxf(String(repeating: "<rref>x", count: 30000)),
        .pango(String(repeating: "<span", count: 50000)),
        .html(String(repeating: " ", count: 40000) + "on=x\n" + String(repeating: " \n", count: 20000)),
        .wikiMarkup(String(repeating: "[[", count: 20000)),
        .pango("<" + String(repeating: "a", count: 50000) + "<b>"),
        .xdxf("<" + String(repeating: "a", count: 50000) + "<b>"),
        .html(String(repeating: "<span>", count: 50000) + String(repeating: "<div>", count: 50000)),
        .html(String(repeating: "<div>", count: 40000)),
        .html(String(repeating: "<b>", count: 40000) + String(repeating: "</i>", count: 40000)),
        .html("<li>Synonyms:" + String(repeating: " ", count: 100000) + "x"),
        .xdxf(String(repeating: "<kreference>x", count: 30000)),
        .pango(String(repeating: "<span foreground=\"red\" weight=\"bold\">x", count: 20000)),
        .html(String(repeating: "<template>", count: 30000)),
        .html(String(repeating: "<!-- a -->", count: 30000)),
        .html(String(repeating: "<!---->", count: 80000)),
        .html(String(repeating: "<a title=\"", count: 20000)),
        .html("<a title=\"\u{E000}DK" + String(repeating: "_", count: 20000) + "\"></a>" + String(repeating: "<b a=\"\"></b>", count: 20000)),
        .xdxf(String(repeating: "<![CDATA[", count: 20000)),
        .html("<svg><foreignObject>" + String(repeating: "<span>", count: 20000) + String(repeating: "</svg>", count: 20000) + "</foreignObject></svg><p>shown</p>"),
    ]

    // One at a time: run side by side they compete for the regex engine and the timing means little.
    @Test(.serialized, arguments: RenderTests.craftedMarkup)
    func craftedMarkupRendersQuickly(part: DefinitionPart) {
        let start = ContinuousClock.now
        _ = render(part)
        _ = DefinitionRenderer.plainText(for: Definition(parts: [part]))
        // Each takes a fraction of a second; the quadratic versions took 30 s or more at these sizes,
        // so the bound leaves room for a busy machine and still catches them.
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func inlineStyleKeepsOnlyHowTextLooks() {
        #expect(render(.html("<span style=\"position:sticky;top:0;color:red\">x</span>")).contains("<span style=\"color:red\">x</span>"))
        #expect(render(.html("<span style=\"color:#00e0e0;background-color:rgb(1, 2, 3)\">x</span>")).contains("style=\"color:#00e0e0;background-color:rgb(1, 2, 3)\""))
        for style in [
            "display:grid", "column-count:2", "position:st\\69 cky", "color:url(x)", "font-weight:bold/*;position:fixed*/",
            "color:red&#59position:fixed&#59inset:0", "padding:0 1%", "padding-left:calc(1% + 1px)",
            "line-height:1e30px", "margin-top:100000px", "margin-top:calc(9999px*9999)", "font-size:infinitypx",
            "color:url(\u{0301}https://evil.example)", "padding:10%\u{0301}", "margin-top:calc(\u{0301}9999px)",
            "font-weight:bold/*\u{0301}comment*/", "color:red\\\u{0301}69",
        ] {
            #expect(!render(.html("<span style=\"\(style)\">x</span>")).contains("style"), "\(style)")
        }
        // Combining mark after ";" still splits CSS declarations.
        #expect(render(.html("<span style=\"color:red;\u{0301}position:fixed\">x</span>")) == "<div class=\"html\"><span style=\"color:red\">x</span></div>")
    }

    @Test func commentsEndWhereABrowserEndsThem() {
        for markup in ["a<!-- c --!>b", "a<!-->b", "a<!--->b", "a<!-- c -->b"] {
            #expect(render(.html(markup)) == "<div class=\"html\">ab</div>", "\(markup)")
        }
    }

    @Test func linksAreClassifiedAsTheBrowserReadsThem() {
        #expect(render(.html("<a href=\"https&#58;//example.org/entry\">x</a>")).contains("href=\"https://example.org/entry\""))
        #expect(render(.html("<a href=\"https&#58//example.org/entry\">x</a>")).contains("href=\"https://example.org/entry\""))
        #expect(render(.html("<a href=\"https://example.org/?q=a&amp-b\">x</a>")).contains("href=\"https://example.org/?q=a&amp;-b\""))
        #expect(render(.html("<a href=\"https://example.org/?a=1&copy=2&notanentity=3\">x</a>")).contains("href=\"https://example.org/?a=1&amp;copy=2&amp;notanentity=3\""))
        #expect(render(.html("<a href=\"https://example.org/?a=1&copy-2\">x</a>")).contains("href=\"https://example.org/?a=1©-2\""))
        #expect(render(.html("<a href=\"&#35;top\">x</a>")).contains("href=\"#top\""))
        #expect(!render(.html("<a href=\"javascript&#58;alert(1)\">x</a>")).contains("href"))
        #expect(!render(.html("<a href=\"javascript&#58alert(1)\">x</a>")).contains("href"))
        #expect(!render(.html("<a href=\"javascript&#000000058;alert(1)\">x</a>")).contains("href"))
        #expect(!render(.html("<a href=\"javascript&#x0000003a;alert(1)\">x</a>")).contains("href"))
        #expect(!render(.html("<a href=\"javascript:\u{0301}alert(1)\">x</a>")).contains("href"))
        #expect(render(.html("<a href=\"ht\ttps://example.org/\">x</a>")).contains("href=\"https://example.org/\""))
        #expect(!render(.html("<a href=\"java\nscript:alert(1)\">x</a>")).contains("href"))
    }

    @Test func urlAndAttributeHardeningRejectsDangerousInputs() {
        // Empty and valueless URL/style attributes are dropped; boolean attributes stay.
        #expect(render(.html("<a href=\"\">a</a><a href>b</a><img src=\"\"><img src><span style>c</span>")) == "<div class=\"html\"><a>a</a><a>b</a><img><img><span>c</span></div>")
        #expect(render(.html("<audio controls src=\"snd.wav\"></audio><ol reversed><li>x</li></ol>"))
            == "<div class=\"html\"><audio controls src=\"ndres://wikt/snd.wav\"></audio><ol reversed><li>x</li></ol></div>")

        // Protocol-relative URLs (including with combining marks) are rejected on both src and href.
        for markup in [
            "<img src=\"//evil.example/x.png\">",
            "<img src=\"//\u{0301}evil.example/x.png\">",
            "<a href=\"//evil.example/page\">x</a>",
            "<a href=\"//\u{0301}evil.example/page\">x</a>",
            "<img src=\"#fragment\">",
            "<img src=\"/\">",
        ] {
            let html = render(.html(markup))
            #expect(!html.contains("src=") && !html.contains("href="), "\(markup) → \(html)")
        }

        // data: sources allow only image/ and audio/ media types.
        #expect(render(.html("<img src=\"data:image/png;base64,AA==\">")).contains("src=\"data:image/png;base64,AA==\""))
        #expect(render(.html("<audio controls src=\"data:AUDIO/wav;base64,AA==\"></audio>")).contains("src=\"data:AUDIO/wav;base64,AA==\""))
        #expect(!render(.html("<img src=\"data:text/html,<script>alert(1)</script>\">")).contains("src="))
        #expect(!render(.html("<img src=\"data:application/javascript,alert(1)\">")).contains("src="))

        // Explicit ndres:// URLs stay scoped to the current dictionary on both src and href.
        #expect(render(.html("<img src=\"ndres://wikt/pic.png\">")).contains("src=\"ndres://wikt/pic.png\""))
        #expect(render(.html("<a href=\"ndres://wikt/pic.png\">x</a>")).contains("href=\"ndres://wikt/pic.png\""))
        #expect(!render(.html("<img src=\"ndres://other/secret.png\">")).contains("src="))
        #expect(!render(.html("<a href=\"ndres://other/secret.png\">x</a>")).contains("href="))
        #expect(!render(.html("<a href=\"ndres://wikt/\">x</a>")).contains("href="))
        #expect(!HTMLSanitizer.clean("<img src=\"ndres://wikt/pic.png\"><a href=\"ndres://wikt/pic.png\">x</a><img src=\"pic.png\">").contains("ndres://"))

        // Duplicate attributes keep only the first valid value.
        #expect(render(.html("<a href=\"javascript:alert(1)\" href=\"https://ok.example\" href=\"https://second.example\">x</a>"))
            == "<div class=\"html\"><a href=\"https://ok.example\">x</a></div>")

        // Unsafe dictionary IDs do not construct ndres:// resource URLs.
        let unsafeHTML = DefinitionRenderer.html(
            for: Definition(parts: [.html("<img src=\"pic.png\"><a href=\"#top\">top</a>"), .resources(["img:a.png"])]),
            dictionaryID: DictionaryID("../evil")
        )
        #expect(!unsafeHTML.contains("ndres://"), "\(unsafeHTML)")
        #expect(!unsafeHTML.contains("src="), "\(unsafeHTML)")
        #expect(unsafeHTML.contains("href=\"#top\""))
    }

    @Test func nestedRemovedElementsGoWhole() {
        let html = render(.html("<template><template></template>draft</template><p>visible</p>"))
        #expect(!html.contains("draft"))
        #expect(html.contains("<p>visible</p>"))
        // …also when the SVG is inside a removed element.
        #expect(render(.html("<template><svg><style/></svg></template><p>shown</p>")).contains("<p>shown</p>"))
        // SVG and MathML honor "/>", raw-text names inside them included, and SVG `<style>` honors CDATA
        // while SVG HTML integration points (`foreignObject`, `desc`, `title`) still parse HTML raw text.
        #expect(render(.html("<svg><svg/></svg>z")).contains("z"))
        #expect(render(.html("<svg><style/></svg><p>shown</p>")).contains("<p>shown</p>"))
        #expect(render(.html("<math><mi>x</mi><title/></math><p>shown</p>")).contains("<p>shown</p>"))
        #expect(render(.html("a<math/>b")).contains("ab"))
        let svgStyleCDATA = render(.html("<svg><style><![CDATA[</style></svg>internal]]></style></svg><p>shown</p>"))
        #expect(!svgStyleCDATA.contains("internal"))
        #expect(svgStyleCDATA.contains("<p>shown</p>"))
        for integration in ["foreignObject", "desc", "title"] {
            let rendered = render(.html("<svg><\(integration)><style></svg></style></\(integration)></svg><p>shown</p>"))
            #expect(rendered.contains("<p>shown</p>"), "\(integration): \(rendered)")
            #expect(!rendered.contains("style"), "\(integration): \(rendered)")
            let withCDATA = render(.html("<svg><\(integration)><![CDATA[><style>]]></\(integration)></svg><p>shown</p>"))
            #expect(withCDATA.contains("<p>shown</p>"), "\(integration) CDATA: \(withCDATA)")
            #expect(!withCDATA.contains("style"), "\(integration) CDATA: \(withCDATA)")
        }
        #expect(render(.html("<math><mtext><![CDATA[><style>]]></mtext></math><p>shown</p>")).contains("<p>shown</p>"))
        for encoding in ["text/html", "application/xhtml+xml", "TEXT/HTML", "text&#47html"] {
            let htmlChild = render(.html("<math><annotation-xml encoding=\"\(encoding)\"><style></math></style></annotation-xml></math><p>shown</p>"))
            #expect(htmlChild.contains("<p>shown</p>"), "\(encoding): \(htmlChild)")
            #expect(!htmlChild.contains("style"), "\(encoding): \(htmlChild)")
            let withCDATA = render(.html("<math><annotation-xml encoding=\"\(encoding)\"><![CDATA[><style>]]></annotation-xml></math><p>shown</p>"))
            #expect(withCDATA.contains("<p>shown</p>"), "\(encoding) CDATA: \(withCDATA)")
            #expect(!withCDATA.contains("style"), "\(encoding) CDATA: \(withCDATA)")
        }
        let mathMLAnnotation = render(.html("<math><annotation-xml encoding=\"MathML-Presentation\"><style><![CDATA[</style></math>internal]]></style></annotation-xml></math><p>shown</p>"))
        #expect(mathMLAnnotation.contains("<p>shown</p>"))
        #expect(!mathMLAnnotation.contains("internal"))
        // HTML5 foreign-content breakout tokens exit `<svg>`/`<math>` back to HTML unless inside an outer removed subtree.
        #expect(render(.html("<svg><p>Definition</p>")) == "<div class=\"html\"><p>Definition</p></div>")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("<svg><p>Definition</p>")])) == "Definition")
        #expect(render(.html("<svg><g><font color=\"red\">Definition</font>")).contains("Definition"))
        let svgFontNoAttr = render(.html("<svg><font>hidden</font></svg><p>shown</p>"))
        #expect(!svgFontNoAttr.contains("hidden"))
        #expect(svgFontNoAttr.contains("<p>shown</p>"))
        #expect(render(.html("<svg></p>Definition")).contains("Definition"))
        let templateSVG = render(.html("<template><svg><p>hidden</p></template><p>shown</p>"))
        #expect(!templateSVG.contains("hidden"))
        #expect(templateSVG.contains("<p>shown</p>"))
        let nestedSVGBreakout = render(.html("<svg><foreignObject><svg><p>hidden</p></foreignObject></svg><p>shown</p>"))
        #expect(!nestedSVGBreakout.contains("hidden"))
        #expect(nestedSVGBreakout.contains("<p>shown</p>"))
        // Nested `<math>` inside `<svg>` inherits SVG namespace so `<style/>` stays self-closing.
        #expect(render(.html("<svg><math><mtext><style/></mtext></math></svg><p>Gloss.</p>")) == "<div class=\"html\"><p>Gloss.</p></div>")
        // `<svg>` directly inside MathML `<annotation-xml>` enters SVG so its `<foreignObject><style>` uses HTML raw text.
        #expect(render(.html("<math><annotation-xml><svg><foreignObject><style></math></style></foreignObject></svg></annotation-xml></math><p>shown</p>")).contains("<p>shown</p>"))
        // An unmatched `</svg>` inside an HTML child of `<foreignObject>` cannot close the outer `<svg>`,
        // while HTML block end tags like `</div>` close eligible open HTML blocks across `<p>` per HTML5 scope rules.
        #expect(render(.html("<svg><foreignObject><div></svg>note</div></foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(render(.html("<svg><foreignObject><span></svg>note</span></foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(render(.html("<svg><foreignObject><div><p>Example</div></foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("<svg><foreignObject><div><p>Example</div></foreignObject></svg><p>Gloss</p>")])) == "Gloss")
        #expect(render(.html("<svg><foreignObject><div><table><tr><td></div></td></tr></table></div></foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("<svg><foreignObject><div><table><tr><td></div></td></tr></table></div></foreignObject></svg><p>Gloss</p>")])) == "Gloss")
        #expect(render(.html("<svg><foreignObject><h2>Hidden</h3></foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("<svg><foreignObject><h2>Hidden</h3></foreignObject></svg><p>Gloss</p>")])) == "Gloss")
        #expect(render(.html("<svg><foreignObject><h2><table><tr><td></h3></td></tr></table></h2></foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(render(.html("<svg><foreignObject>" + String(repeating: "<span>", count: 500) + String(repeating: "</svg>", count: 500) + String(repeating: "</span>", count: 500) + "</foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(render(.html("<svg><foreignObject>" + String(repeating: "<span>", count: 500) + String(repeating: "</svg>", count: 500) + "</foreignObject></svg><p>Gloss</p>")) == "<div class=\"html\"></div>")
        #expect(render(.html("<template><svg/><style></template></style></template><p>shown</p>")).contains("<p>shown</p>"))
        // Nor tag-like text in raw text inside it.
        #expect(render(.html("<template><style><template></style></template><p>shown</p>")).contains("<p>shown</p>"))
        // Only real tags count, not text in a quoted attribute.
        #expect(render(.html("<template><span title=\"<template>\">x</span></template><p>shown</p>")).contains("<p>shown</p>"))
    }

    @Test func endTagsOfElementsPastTheDepthCapEndNothing() {
        let deep = String(repeating: "<span>", count: 128) + "<span>child</span>after"
        let html = HTMLSanitizer.clean(deep)
        // "after" stays inside all 128 written spans.
        #expect(html.hasSuffix("childafter" + String(repeating: "</span>", count: 128)))

        // A dropped element left open goes with the element it was inside.
        let stale = HTMLSanitizer.clean(String(repeating: "<i>", count: 127) + "<b><span>x</b><span>y</span>z")
        #expect(stale.contains("<span>y</span>z"), "\(stale)")
    }

    @Test func rowSpansAreSmall() {
        #expect(render(.html("<table><tr><td rowspan=3>x</td></tr></table>")).contains("<td rowspan=\"3\">"))
        #expect(render(.html("<table><tr><td rowspan=\"&#50;\" colspan=\"&#51;\">x</td></tr></table>")).contains("<td rowspan=\"2\" colspan=\"3\">"))
        #expect(render(.html("<table><colgroup span=\"&#52;\"></colgroup><tr><td>x</td></tr></table>")).contains("<colgroup span=\"4\">"))
        for span in ["65534", "0", "-1", "2x", "&#48;", "&#54;&#53;&#53;&#51;&#52;"] {
            #expect(!render(.html("<table><tr><td rowspan=\(span)>x</td></tr></table>")).contains("rowspan"), "\(span)")
        }
    }

    @Test func tableGridsAreBounded() {
        func rows(_ html: String) -> Int { HTMLSanitizer.clean(html).components(separatedBy: "<tr>").count - 1 }
        let limit = HTMLSanitizer.maxGridSlots
        // Wide columns, from cells or column groups, then many rows: first two rows fit (40,000),
        // third row (60,000) is dropped.
        let wide = "<table><tr>" + String(repeating: "<td colspan=1000>x", count: 20)
        #expect(rows(wide + String(repeating: "<tr>", count: 20000) + "</table>") == 2)
        let groups = "<table>" + String(repeating: "<colgroup span=1000></colgroup>", count: 20)
        #expect(rows(groups + String(repeating: "<tr>", count: 20000) + "</table>") == 2)
        // `<colgroup>` with child `<col>` elements counts only its `<col>` spans (not both).
        let colgroupWithCols = "<table>" + String(repeating: "<colgroup><col></colgroup>", count: 100)
            + String(repeating: "<tr>" + String(repeating: "<td>x</td>", count: 100) + "</tr>", count: 300) + "</table>"
        #expect(rows(colgroupWithCols) == 300)
        let colgroupSpanReplaced = "<table><colgroup span=\"1000\"><col></colgroup>"
            + String(repeating: "<tr><td>x</td></tr>", count: 100) + "</table>"
        #expect(rows(colgroupSpanReplaced) == 100)
        let cells = "<table><tr>" + String(repeating: "<td>x", count: 20000)
        #expect(rows(cells + String(repeating: "<tr><td>y", count: 20000) + "</table>") == 2)
        // Empty rows still charge at least one slot each, so 60,000 empty rows cap at maxGridSlots.
        #expect(rows("<table>" + String(repeating: "<tr></tr>", count: 60000) + "</table>") == limit)
        // A table in each cell doesn't reset the outer row's width.
        let smallNested = "<table><tr><td><table><tr><td>a</td></tr></table></td><td><table><tr><td>b</td></tr></table></td></tr></table>"
        #expect(HTMLSanitizer.clean(smallNested) == smallNested)
        let nested = HTMLSanitizer.clean("<table><tr>" + String(repeating: "<td><table><tr><td>i</table>", count: 2000)
            + String(repeating: "<tr>", count: 20000) + "</table>")
        let width = nested.components(separatedBy: "<td><table>").count - 1
        let outerRows = (nested.components(separatedBy: "<tr>").count - 1) - width
        #expect(width > 0)
        #expect(outerRows < 100)
        #expect(width * outerRows + width <= limit, "\(width)x\(outerRows)")
        // Separate tables are budgeted individually and summed, not multiplied across each other.
        let tallTable = "<table>" + String(repeating: "<tr><td>a</td></tr>", count: 300) + "</table>"
        let wideTable = "<table><tr>" + String(repeating: "<td>b</td>", count: 200) + "</tr></table>"
        let separate = HTMLSanitizer.clean(tallTable + wideTable)
        #expect(separate == tallTable + wideTable)
        let singleTallThenWide = "<table>" + String(repeating: "<tr><td>a</td></tr>", count: 300)
            + "<tr>" + String(repeating: "<td>b</td>", count: 200) + "</tr></table>"
        #expect(HTMLSanitizer.clean(singleTallThenWide).components(separatedBy: "<td>b</td>").count - 1 < 200)
        // Row spans only count while active: 150 pairs of two-column rows (600 logical slots) stay intact.
        let pairedRowSpans = "<table>"
            + String(repeating: "<tr><td rowspan=\"2\">a</td><td>b</td></tr><tr><td>c</td></tr>", count: 150)
            + "</table>"
        #expect(HTMLSanitizer.clean(pairedRowSpans) == pairedRowSpans)
        // Active row spans whose real grid dimensions exceed the cap still drop excess cells.
        let hugeRowSpan = "<table><tr>" + String(repeating: "<td rowspan=\"20\" colspan=\"100\">x</td>", count: 30) + "</tr></table>"
        #expect(HTMLSanitizer.clean(hugeRowSpan).components(separatedBy: "<td ").count - 1 == 25)
        // Row spans stop adding width at row-group boundaries while retaining rows allocated by
        // `rowspan` in the grid budget (matching WebKit's `RenderTableSection::addCell`).
        let rowGroup = "<tbody><tr>" + String(repeating: "<td rowspan=\"20\">x</td>", count: 100) + "</tr></tbody>"
        let fifteenGroups = "<table>" + String(repeating: rowGroup, count: 15) + "</table>"
        #expect(HTMLSanitizer.clean(fifteenGroups) == fifteenGroups)
        let fortyGroups = "<table>" + String(repeating: rowGroup, count: 40) + "</table>"
        #expect(HTMLSanitizer.clean(fortyGroups).components(separatedBy: "<td ").count - 1 == 2500)
        // Captions and column groups end an implicit row group, retaining its rowspan rows.
        let captionRow = "<tr>" + String(repeating: "<td rowspan=\"20\">x</td>", count: 100) + "</tr><caption>c</caption>"
        let fortyCaptionGroups = "<table>" + String(repeating: captionRow, count: 40) + "</table>"
        #expect(HTMLSanitizer.clean(fortyCaptionGroups).components(separatedBy: "<td ").count - 1 == 2500)
        let separateGroupOverhang = "<table><tbody><tr>" + String(repeating: "<td rowspan=\"20\" colspan=\"100\">x</td>", count: 20)
            + "</tr></tbody><tbody><tr><td>kept</td></tr></tbody></table>"
        #expect(HTMLSanitizer.clean(separateGroupOverhang) == separateGroupOverhang)
        // Removed comments/markup and stripped tags cannot splice adjacent runs into new character
        // references, while recognized semicolonless references before removed comments stay decoded.
        #expect(HTMLSanitizer.clean("Copyright &copy<!-- note --> 2026") == "Copyright &copy; 2026")
        #expect(HTMLSanitizer.clean("Copyright &#169<!-- note --> 2026") == "Copyright &#169; 2026")
        #expect(HTMLSanitizer.clean("Use &am<!-- note -->p; literally") == "Use &amp;amp; literally")
        #expect(HTMLSanitizer.clean("Use &am<!-- a --><!-- b -->p; literally") == "Use &amp;amp; literally")
        #expect(HTMLSanitizer.clean("Use &am<script>x</script>p; literally") == "Use &amp;amp; literally")
        #expect(HTMLSanitizer.clean("Use &#<!-- note -->65; literally") == "Use &amp;#65; literally")
        #expect(HTMLSanitizer.clean("Use &am<b>p;</b> literally") == "Use &am<b>p;</b> literally")
        #expect(HTMLSanitizer.clean("Use &amp; literally") == "Use &amp; literally")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("Use &am<!-- note -->p; literally")])) == "Use &amp; literally")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("Use &am<b>p;</b> literally")])) == "Use &amp; literally")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("Use &amp;amp; literally")])) == "Use &amp; literally")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("The &alpha; form &amp; &CounterClockwiseContourIntegral; &notanentity; &bogus;.")])) == "The α form & ∳ ¬anentity; &bogus;.")
        #expect(DefinitionRenderer.summary(for: Definition(parts: [.html("The &alpha; &copy 2026 &bogus; form.")]), word: "test") == "The α © 2026 &bogus; form.")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("<p>one</p><table><tr><td>a</td><td>b</td></tr></table>")])) == "one\na b")
        // Implicit rows created by cells outside `<tr>` stay bounded when followed by explicit rows.
        let implicitRowThenRows = HTMLSanitizer.clean("<table>" + String(repeating: "<td>x</td>", count: 20000)
            + String(repeating: "<tr></tr>", count: 10) + "</table>")
        let implicitWidth = implicitRowThenRows.components(separatedBy: "<td>x</td>").count - 1
        let explicitRows = implicitRowThenRows.components(separatedBy: "<tr>").count - 1
        #expect(implicitWidth == 20_000)
        #expect(explicitRows == 1)
        // Multi-part definitions share one grid budget, while a single full-budget part renders whole
        // and each new definition starts with a fresh budget.
        let halfCapRow = "<tr>" + String(repeating: "<td colspan=\"100\">x</td>", count: 2) + "</tr>"
        let table30k = "<table>" + String(repeating: halfCapRow, count: 150) + "</table>"
        let table50k = "<table>" + String(repeating: halfCapRow, count: 250) + "</table>"
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(table50k)]), dictionaryID: id)
            .components(separatedBy: "<tr>").count - 1 == 250)
        let twoParts = DefinitionRenderer.html(for: Definition(parts: [.html(table30k), .html(table30k)]), dictionaryID: id)
        #expect(twoParts.components(separatedBy: "<tr>").count - 1 == 250)
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(table30k)]), dictionaryID: id)
            .components(separatedBy: "<tr>").count - 1 == 150)
        // Real tables are kept whole, spans included.
        let row = "<tr><th colspan=\"2\">h</th>" + String(repeating: "<td>x</td>", count: 10) + "</tr>"
        let table = "<table>" + String(repeating: row, count: 40) + "</table>"
        #expect(HTMLSanitizer.clean(table) == table)
        for span in ["1001", "0", "-1", "2x"] {
            #expect(!render(.html("<table><tr><td colspan=\(span)>x</td></tr></table>")).contains("colspan"), "\(span)")
        }
    }

    @Test func unquotedAttributesAreRewrittenToo() {
        let html = render(.html("<img src=pic/a.png><a href=other>see</a>"))
        #expect(html.contains("src=\"ndres://wikt/pic/a.png\""))
        #expect(html.contains("href=\"bword://other\""))
    }

    @Test func lookupLinksAreBuiltFromText() {
        #expect(render(.wikiMarkup("[[a<b]]")).contains("href=\"bword://a%3Cb\""))
        #expect(render(.wikiMarkup("[[rock & roll]]")).contains("href=\"bword://rock%20&amp;%20roll\""))
    }

    @Test func datingNotesOnlyChangeText() {
        let html = render(.html("<p title=\"[from 1754]\">Run [from 1754]</p>"))
        #expect(html.contains("title=\"[from 1754]\""))
        #expect(html.contains("Run <span class=\"note\">[from 1754]</span>"))

        let withAngleInQuote = render(.html("<p title=\"a > [from 1754]\">Run [from 1754]</p>"))
        #expect(withAngleInQuote.contains("title=\"a &gt; [from 1754]\""))
        #expect(withAngleInQuote.contains("Run <span class=\"note\">[from 1754]</span>"))

        let withMarkupInQuote = render(.html("<div title=\"<p><b>Noun</b></p>\"><p><b>Noun</b></p></div>"))
        #expect(withMarkupInQuote == "<div class=\"html\"><div title=\"&lt;p&gt;&lt;b&gt;Noun&lt;/b&gt;&lt;/p&gt;\"><h4 class=\"pos\">Noun</h4></div></div>")
    }

    @Test func pronunciationsAreTextAndOnlyFromTheStart() {
        let entity = Definition(parts: [.html("/k&aelig;t/ <b>noun</b>")])
        #expect(DefinitionRenderer.pronunciation(in: entity) == "/kæt/")
        #expect(!DefinitionRenderer.html(for: entity, dictionaryID: id).contains("&amp;aelig;"))
        // Nor does a line break in it.
        let lineBreak = Definition(parts: [.phonetic("/a/\n"), .plainText("def")])
        #expect(!DefinitionRenderer.html(for: lineBreak, dictionaryID: id, hidesPronunciation: true).contains("/a/"))
        // Blank parts before it don't stop it being hidden.
        let blankFirst = Definition(parts: [.plainText("  "), .phonetic("/θɪŋ/"), .plainText("A thing.")])
        #expect(DefinitionRenderer.pronunciation(in: blankFirst) == "/θɪŋ/")
        #expect(!DefinitionRenderer.html(for: blankFirst, dictionaryID: id, hidesPronunciation: true).contains("θɪŋ"))
        // An oversized one stays in its section, where the height cap applies, even when hiding the header's copy.
        let oversized = Definition(parts: [.phonetic(String(repeating: "a", count: 81)), .plainText("A thing.")])
        #expect(DefinitionRenderer.pronunciation(in: oversized) == nil)
        #expect(DefinitionRenderer.html(for: oversized, dictionaryID: id, hidesPronunciation: true).contains(String(repeating: "a", count: 81)))
        // Counted in scalars: this is one `Character`.
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.phonetic("a" + String(repeating: "\u{1F3FB}", count: 100))])) == nil)
        // A later part's pronunciation stays where it is rather than showing twice.
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("noun. A thing."), .phonetic("/θɪŋ/")])) == nil)
    }

    @Test func bracketedLabelsAreNotPronunciations() {
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("[Archaic] to move")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("[UK] a lorry")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("[ˈkaza] house")])) == "[ˈkaza]")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("[&#712;kaza] house")])) == "[ˈkaza]")
    }

    @Test func pronunciationOpeningAParagraphIsShownOnce() {
        let definition = Definition(parts: [.html("<p>/ɹʌn/</p><p>To move.</p>")])
        #expect(DefinitionRenderer.pronunciation(in: definition) == "/ɹʌn/")
        let html = DefinitionRenderer.html(for: definition, dictionaryID: id, hidesPronunciation: true)
        #expect(!html.contains("ɹʌn"))
        #expect(html.contains("<p>To move.</p>"))

        let attributed = Definition(parts: [.html("<p class=\"entry\">/ɹʌn/</p><p>To move.</p>")])
        #expect(DefinitionRenderer.pronunciation(in: attributed) == "/ɹʌn/")
        #expect(DefinitionRenderer.html(for: attributed, dictionaryID: id, hidesPronunciation: true) == "<div class=\"html\"><p>To move.</p></div>")

        let inlineAttributed = Definition(parts: [.html("<p class=\"entry\" dir=\"ltr\" onclick=\"evil()\">/ɹʌn/ To move.</p>")])
        #expect(DefinitionRenderer.pronunciation(in: inlineAttributed) == "/ɹʌn/")
        #expect(DefinitionRenderer.html(for: inlineAttributed, dictionaryID: id, hidesPronunciation: true) == "<div class=\"html\"><p class=\"entry\" dir=\"ltr\">To move.</p></div>")
    }

    @Test func quotesInSingleQuotedValuesStayInsideTheAttribute() {
        let html = render(.html("<img src='pic/a\"b.png'>"))
        #expect(html.contains("src=\"ndres://wikt/pic/a&quot;b.png\""))
    }

    @Test func convertsXDXF() {
        let html = render(.xdxf("<k>run</k>\n<tr>rʌn</tr> <abr>v.</abr> <c c=\"red\">fast</c> <c c=\"\">plain</c> see <kref>sprint</kref><ex>I run daily</ex><bogus>kept</bogus>"))
        #expect(html.contains("<span class=\"k\">run</span><br>"))
        #expect(html.contains("<span class=\"tr\">[rʌn]</span>"))
        #expect(html.contains("<abbr>v.</abbr>"))
        #expect(html.contains("<span style=\"color:red\">fast</span>"))
        #expect(html.contains("<span class=\"c\">plain</span>"))
        #expect(html.contains("<a href=\"bword://sprint\">sprint</a>"))
        #expect(html.contains("<div class=\"ex\">I run daily</div>"))
        #expect(html.contains("kept"))
        #expect(!html.contains("bogus"))

        // Adjacent <ex_orig> and <ex_tran> children stay visibly separated without altering plain <ex>,
        // and <ex> separates examples from preceding gloss text in plain text and previews.
        let bilingualExample = Definition(parts: [.xdxf("<ex><ex_orig>I run.</ex_orig><ex_tran>Je cours.</ex_tran></ex>")])
        #expect(render(bilingualExample.parts[0])
            == "<div class=\"xdxf\"><div class=\"ex\"><span class=\"ex-orig\">I run.</span><br><span class=\"ex-tran\">Je cours.</span></div></div>")
        #expect(DefinitionRenderer.plainText(for: bilingualExample) == "I run.\nJe cours.")
        #expect(render(.xdxf("<ex><ex_orig>I run.</ex_orig>\n<ex_tran>Je cours.</ex_tran></ex>"))
            == "<div class=\"xdxf\"><div class=\"ex\"><span class=\"ex-orig\">I run.</span><br><span class=\"ex-tran\">Je cours.</span></div></div>")
        #expect(render(.xdxf("<ex><ex_orig>I run.</ex_orig> — <ex_tran>Je cours.</ex_tran></ex>"))
            == "<div class=\"xdxf\"><div class=\"ex\"><span class=\"ex-orig\">I run.</span> — <span class=\"ex-tran\">Je cours.</span></div></div>")
        let glossAndExample = Definition(parts: [.xdxf("<deftext>A feline.</deftext><ex><ex_orig>The cat sleeps.</ex_orig><ex_tran>Le chat dort.</ex_tran></ex>")])
        #expect(DefinitionRenderer.plainText(for: glossAndExample) == "A feline.\nThe cat sleeps.\nLe chat dort.")
        #expect(DefinitionRenderer.summary(for: glossAndExample, word: "cat") == "A feline. · The cat sleeps. · Le chat dort.")
    }

    @Test func convertsPangoSpans() {
        #expect(render(.pango("<span foreground=\"blue\" weight=\"bold\">noun</span>\n<i>a thing</i><span foreground=\"x;background:url(evil)\" style=\"ITALIC\" underline=\"\">x</span>"))
            == "<div class=\"pango\"><span style=\"color:blue;font-weight:bold\">noun</span><br><i>a thing</i><span style=\"font-style:italic\">x</span></div>")
        #expect(render(.pango("<span fgcolor=\"red\" font_weight=\"bold\" font_style=\"italic\">x</span><span font_weight=\"light\" font_style=\"OBLIQUE\">y</span>"))
            == "<div class=\"pango\"><span style=\"color:red;font-weight:bold;font-style:italic\">x</span><span style=\"font-weight:300;font-style:oblique\">y</span></div>")
        #expect(render(.pango("<span underline=\"single\">a</span><span underline=\"double\">b</span><span underline=\"error\">c</span><span underline=\"none\">d</span>"))
            == "<div class=\"pango\"><span style=\"text-decoration:underline\">a</span><span style=\"text-decoration:underline;text-decoration-style:double\">b</span><span style=\"text-decoration:underline;text-decoration-style:wavy\">c</span><span>d</span></div>")
        #expect(render(.pango("line1\r\nline2\rline3")) == "<div class=\"pango\">line1<br>line2<br>line3</div>")
    }

    @Test func convertsWikiLinks() {
        let html = render(.wikiMarkup("'''run''' — see [[sprint]], [[dash|a dash]] or [[ice cream]]"))
        #expect(html.contains("<b>run</b>"))
        #expect(html.contains("<a href=\"bword://sprint\">sprint</a>"))
        #expect(html.contains("<a href=\"bword://dash\">a dash</a>"))
        #expect(html.contains("<a href=\"bword://ice%20cream\">ice cream</a>"))
    }

    @Test func plainTextFlattensMarkup() {
        let text = DefinitionRenderer.plainText(for: Definition(parts: [.phonetic("rʌn"), .html("<ol><li>to move</li><li>to flow &amp; pour</li></ol>")]))
        #expect(text == "rʌn\nto move\nto flow & pour")
    }

    @Test func plainTextKeepsCellsAndRulesApart() {
        let table = "<table><tr><th>sg</th><th>pl</th></tr><tr><td>Haus</td><td>Häuser</td></tr></table>line3<hr>after"
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html(table)])) == "sg pl\nHaus Häuser\nline3\nafter")
    }

    @Test func plainTextLeavesOutMarkupNotMeantAsText() {
        let text = DefinitionRenderer.plainText(for: Definition(parts: [
            .html("<style>.a{color:red}</style>Caf&eacute;"),
            .wikiMarkup("'''fruit''' of the [[tree]]"),
        ]))
        #expect(text == "Café\nfruit of the tree")
    }

    @Test func xdxfKeepsItsBlocksAndDropsScriptsInPlainText() {
        let definition = Definition(parts: [.xdxf("<k>cat</k><def>A feline.</def><script>secret</script>")])
        #expect(DefinitionRenderer.plainText(for: definition) == "cat\nA feline.")
        #expect(DefinitionRenderer.summary(for: definition, word: "cat") == "A feline.")
        #expect(!render(.xdxf("a<script>secret</script>b")).contains("secret"))
        #expect(!render(.pango("a<style>secret</style>b")).contains("secret"))
    }

    @Test func resourceNamesAreEscapedNormalizedAndEmbeddedImagesTyped() {
        #expect(render(.resources(["img:x&amp.png"])).contains("src=\"ndres://wikt/x&amp;amp.png\""))
        #expect(render(.resources(["img:/pic.png", "snd:///audio/say.wav", "img:///"])).contains("<img src=\"ndres://wikt/pic.png\" alt=\"\"><audio controls src=\"ndres://wikt/audio/say.wav\"></audio>"))
        #expect(!render(.resources(["img:///"])).contains("ndres://"))

        #expect(render(.image(Data([0x89, 0x50, 0x4E, 0x47, 0x0D]))).contains("data:image/png;base64,"))
        #expect(render(.image(Data([0x47, 0x49, 0x46, 0x38]))).contains("data:image/gif;base64,"))
        #expect(render(.image(Data([0x42, 0x4D, 0x00, 0x00]))).contains("data:image/bmp;base64,"))
        #expect(render(.image(Data("RIFF\u{0000}\u{0000}\u{0000}\u{0000}WEBP".utf8))).contains("data:image/webp;base64,"))
        #expect(render(.image(Data("  <svg/>".utf8))).contains("data:image/svg+xml;base64,"))
        #expect(render(.image(Data("<?xml version=\"1.0\"?><!-- icon --><!DOCTYPE svg><svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8))).contains("data:image/svg+xml;base64,"))
        #expect(render(.image(Data("<!DOCTYPE svg [<!-- Artist's note -->]><svg/>".utf8))).contains("data:image/svg+xml;base64,"))
        #expect(render(.image(Data("<!DOCTYPE svg [<?pi don't ?>]><svg/>".utf8))).contains("data:image/svg+xml;base64,"))
        let longPrologSVG = Data(("<!-- " + String(repeating: "a", count: 5000) + " --><svg/>").utf8)
        #expect(render(.image(longPrologSVG)).contains("data:image/svg+xml;base64,"))
        #expect(render(.image(Data("<svg:svg/>".utf8))).contains("data:image/svg+xml;base64,"))
        let bomSVG = Data([0xEF, 0xBB, 0xBF]) + Data("  <svg/>".utf8)
        #expect(render(.image(bomSVG)) == "<img src=\"data:image/svg+xml;base64,\(bomSVG.base64EncodedString())\" alt=\"\">")
        let utf16BESVG = Data([0xFE, 0xFF]) + Data("<?xml version=\"1.0\"?><svg/>".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        #expect(render(.image(utf16BESVG)) == "<img src=\"data:image/svg+xml;base64,\(utf16BESVG.base64EncodedString())\" alt=\"\">")
        let utf16LESVG = Data([0xFF, 0xFE]) + Data("\t<?xml version=\"1.0\"?><svg/>".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        #expect(render(.image(utf16LESVG)) == "<img src=\"data:image/svg+xml;base64,\(utf16LESVG.base64EncodedString())\" alt=\"\">")
        #expect(render(.image(Data([0xFF, 0xD8, 0xFF, 0xE0]))).contains("data:image/jpeg;base64,"))
        #expect(render(.image(Data([0x00, 0x00, 0x00, 0x1C]) + Data("ftypavif".utf8))).contains("data:image/avif;base64,"))
        // AVIF with `mif1` major brand and `avif` compatible brand inside declared `ftyp` bounds.
        let mif1Avif = Data([0x00, 0x00, 0x00, 0x18]) + Data("ftypmif1".utf8) + Data([0, 0, 0, 0]) + Data("miafavif".utf8)
        #expect(render(.image(mif1Avif)).contains("data:image/avif;base64,"))
        // Bytes past the declared `ftyp` box size don't override a genuine HEIC brand.
        let mif1HeicWithTrailingAvif = Data([0x00, 0x00, 0x00, 0x14]) + Data("ftypmif1".utf8) + Data([0, 0, 0, 0]) + Data("heicavif".utf8)
        #expect(render(.image(mif1HeicWithTrailingAvif)).contains("data:image/heic;base64,"))
        #expect(render(.image(Data([0x00, 0x00, 0x00, 0x18]) + Data("ftypheic".utf8))).contains("data:image/heic;base64,"))
        #expect(render(.image(Data([0x49, 0x49, 0x2A, 0x00]))).contains("data:image/tiff;base64,"))
        #expect(render(.image(Data([0x00, 0x00, 0x01, 0x00]))).contains("data:image/x-icon;base64,"))
        // Unrecognized image bytes and non-SVG XML are omitted rather than mislabeled as JPEG or SVG.
        #expect(render(.image(Data("<?xml version=\"1.0\"?><note>x</note>".utf8))) == "")
        #expect(render(.image(Data("<html><body/></html>".utf8))) == "")
        let utf16LENonSVG = Data([0xFF, 0xFE]) + Data("<note/>".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        #expect(render(.image(utf16LENonSVG)) == "")
        #expect(render(.image(Data([0xFF, 0xFE, 0x00, 0x00, 0x3C, 0x00]))) == "")
        #expect(render(.image(Data([0x01, 0x02, 0x03, 0x04]))) == "")
        // Apostrophes inside unquoted attribute values don't open quoted scanning in lineBreaksInText or stripTags.
        #expect(render(.pango("<b title=can't>x</b>\nnext")).contains("<br>next"))
        #expect(HTML.stripTags("<b title=can't>x</b>") == "x")
    }

    @Test func attributesAreReadWhole() {
        #expect(HTML.attribute("c", in: " title=\"c=red\" c=\"blue\"") == "blue")
        #expect(HTML.attribute("href", in: " title='href=javascript:x'") == nil)
        #expect(HTML.attribute("foreground", in: " FOREGROUND = red weight=bold") == "red")
        #expect(HTML.attribute("weight", in: " foreground=red weight='bold'") == "bold")
    }

    @Test func convertersReadWholeTagsAndKeepTagsWhole() {
        // A ">" inside a quoted value belongs to the value.
        #expect(render(.pango("<span foreground=\"red\" title=\"a>b\">x</span>")) == "<div class=\"pango\"><span style=\"color:red\">x</span></div>")
        // Newlines inside a tag (including after a quoted ">") don't become line breaks; ones in text do.
        #expect(render(.pango("<span\nforeground=\"red\">x</span>\nnext")) == "<div class=\"pango\"><span style=\"color:red\">x</span><br>next</div>")
        #expect(render(.pango("<b title=\"a>\nb\">x</b>\nnext")) == "<div class=\"pango\"><b title=\"a&gt;\nb\">x</b><br>next</div>")
        #expect(render(.xdxf("<b title=\"a>\nb\">x</b>\nnext")) == "<div class=\"xdxf\"><b title=\"a&gt;\nb\">x</b><br>next</div>")
        // Supported XDXF resource references render dictionary-scoped media; unsupported types keep a text span.
        #expect(render(.xdxf("<c c=\"red\"><rref type=\"image\">cat.png</rref></c>after"))
            == "<div class=\"xdxf\"><span style=\"color:red\"><img src=\"ndres://wikt/cat.png\" alt=\"\"></span>after</div>")
        #expect(render(.xdxf("<rref type=\"sound\">say.wav</rref><rref>pic.png</rref>"))
            == "<div class=\"xdxf\"><audio controls src=\"ndres://wikt/say.wav\"></audio><img src=\"ndres://wikt/pic.png\" alt=\"\"></div>")
        // Self-closing <rref> and explicit lctn attributes render media; byte-range slices stay text fallback.
        #expect(render(.xdxf("<rref lctn=\"audio/cat.mp3\"/>"))
            == "<div class=\"xdxf\"><audio controls src=\"ndres://wikt/audio/cat.mp3\"></audio></div>")
        #expect(render(.xdxf("<rref lctn=\" cat.png\"/>"))
            == "<div class=\"xdxf\"><img src=\"ndres://wikt/%20cat.png\" alt=\"\"></div>")
        #expect(render(.xdxf("<rref lctn=\"   \" type=\"image\">cat.png</rref>"))
            == "<div class=\"xdxf\"><img src=\"ndres://wikt/cat.png\" alt=\"\"></div>")
        #expect(render(.xdxf("<rref lctn=\"audio/cat.mp3\" type=\"audio/mpeg\">cat</rref>"))
            == "<div class=\"xdxf\"><audio controls src=\"ndres://wikt/audio/cat.mp3\"></audio></div>")
        #expect(render(.xdxf("<rref lctn=\"cat.mp3\" start=\"0\"/>"))
            == "<div class=\"xdxf\"><audio controls src=\"ndres://wikt/cat.mp3\"></audio></div>")
        #expect(render(.xdxf("<rref lctn=\"cat.mp3\" start=\"0\" size=\"4096\"/>"))
            == "<div class=\"xdxf\"><span class=\"rref\">cat.mp3</span></div>")
        #expect(render(.xdxf("<rref type=\"audio/ogg\" start=\"1024\" size=\"4096\">pronunciations.ogg</rref>"))
            == "<div class=\"xdxf\"><span class=\"rref\">pronunciations.ogg</span></div>")
        #expect(render(.xdxf("<rref lctn=\"pronunciations.ogg\" start=\"1024\" size=\"4096\"/>"))
            == "<div class=\"xdxf\"><span class=\"rref\">pronunciations.ogg</span></div>")
        #expect(render(.xdxf("<rref type=\"audio/ogg\">pronunciations.ogg</rref>"))
            == "<div class=\"xdxf\"><audio controls src=\"ndres://wikt/pronunciations.ogg\"></audio></div>")
        // Non-breaking spaces in <rref> filenames are preserved before URL encoding, matching .resources.
        #expect(render(.xdxf("<rref type=\"image\">cat\u{00A0}icon.png</rref>"))
            == "<div class=\"xdxf\"><img src=\"ndres://wikt/cat%C2%A0icon.png\" alt=\"\"></div>")
        #expect(render(.xdxf("<c c=\"red\"><rref type=\"video\">clip.mp4</rref></c>after"))
            .contains("<span style=\"color:red\"><span class=\"rref\">clip.mp4</span></span>after"))
        #expect(render(.xdxf("<c c=\"red\"><rref>notes.pdf</rref></c>after"))
            .contains("<span style=\"color:red\"><span class=\"rref\">notes.pdf</span></span>after"))
    }

    @Test func lookupLinksEncodePortAndUserCharacters() {
        #expect(render(.wikiMarkup("[[a:80]] [[a@b]]")).contains("href=\"bword://a%3A80\""))
        #expect(render(.wikiMarkup("[[a@b]]")).contains("href=\"bword://a%40b\""))
    }

    @Test func sanitizerFollowsTheBrowserOnRarerShapes() {
        // Nothing ends <plaintext>.
        #expect(!render(.html("<plaintext>hidden</plaintext>more")).contains("more"))
        // In `a=b/>` the "/" belongs to the value, so the svg is still open.
        #expect(render(.html("<svg a=b/>x</svg>y")) == "<div class=\"html\">y</div>")
        // A link inside a table cell doesn't end the link around the table.
        let nested = "<a href=\"https://a.org/\">x<table><tr><td><a href=\"https://b.org/\">y</a></td></tr></table></a>"
        #expect(render(.html(nested)) == "<div class=\"html\">\(nested)</div>")
    }

    @Test func round12Details() {
        // "/" is encoded, and only the "//" after "bword:" is taken off.
        #expect(render(.wikiMarkup("[[and/or]]")).contains("href=\"bword://and%2For\""))
        #expect(render(.html("<a href=\"bword:///term\">x</a>")).contains("href=\"bword://%2Fterm\""))
        // A raw-text end tag is read whole, quotes and all.
        #expect(render(.html("<style>x</style a=\">\">shown")) == "<div class=\"html\">shown</div>")
        // An end tag inside a cell doesn't close what's open around the table.
        let html = render(.html("<b>x<table><tr><td></b>y</td></tr></table>z</b>"))
        #expect(html == "<div class=\"html\"><b>x<table><tr><td>y</td></tr></table>z</b></div>", "\(html)")
        // Pango's long hex colours become CSS ones.
        #expect(render(.pango("<span foreground=\"#ffff00000000\">x</span>")).contains("style=\"color:#ff0000\""))
        #expect(render(.pango("<span foreground=\"#fff000000\">x</span>")).contains("style=\"color:#ff0000\""))
    }

    @Test func round13Details() {
        // A preformatted block is its own line in plain text.
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("<b>Forms</b><pre>singular</pre>Next")])) == "Forms\nsingular\nNext")
        // Past the cap, implied ends ignore the elements left out, as the browser never sees them:
        // `<col>` ends the cell, so it's ended here too before `<col>` is written.
        let cell = HTMLSanitizer.clean("<table><tr><td><i>" + String(repeating: "<b>", count: 124) + "<table><col></i><section><table></table></section>X")
        #expect(cell.contains("</b></i></td>"), "\(cell.suffix(120))")
        #expect(!cell.contains("<td><i>" + String(repeating: "<b>", count: 124) + "<col>"))
        // A row group ends a column group, so a stray `</colgroup>` in a cell is ignored.
        let columns = render(.html("<table><colgroup><col><tbody><tr><td>a</colgroup>b</td></tr></tbody></table>"))
        #expect(columns == "<div class=\"html\"><table><colgroup><col></colgroup><tbody><tr><td>ab</td></tr></tbody></table></div>", "\(columns)")
        // A caption ends the row and row group, so a stray `</tr>` in it is ignored.
        let caption = render(.html("<table><tbody><tr><td>A<caption>B</tr>C</caption></table>"))
        #expect(caption == "<div class=\"html\"><table><tbody><tr><td>A</td></tr></tbody><caption>BC</caption></table></div>", "\(caption)")
        // A nested list hides the item it's in from a `</li>` inside it.
        let list = render(.html("<ul><li>Outer<ul></li><li>Inner</li></ul></li></ul>"))
        #expect(list == "<div class=\"html\"><ul><li>Outer<ul><li>Inner</li></ul></li></ul></div>", "\(list)")
        // Only spaces and C0 controls are trimmed around a URL, as in a browser.
        #expect(render(.html("<a href=\"https://example.org/a\u{00A0}\">x</a>")).contains("href=\"https://example.org/a\u{00A0}\""))
        // A percent-encoded extension still names a resource.
        #expect(render(.html("<a href=\"pic/figure%2Epng\">x</a>")).contains("href=\"ndres://wikt/pic/figure%2Epng\""))
        // Pango's attribute values are read with their character references.
        #expect(render(.pango("<span foreground=\"&#114;ed\">x</span>")).contains("style=\"color:red\""))
        // Sections are blocks in plain text too.
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("<section>one</section><section>two</section>")])) == "one\ntwo")
        // A bogus comment inside a removed element hides its own "</template>".
        #expect(render(.html("<template><!note </template><p>draft</p></template><p>shown</p>")) == "<div class=\"html\"><p>shown</p></div>")
        // XDXF end tags may have space before the ">".
        #expect(render(.xdxf("<kref>cat</kref >")).contains("<a href=\"bword://cat\">cat</a>"))
        // XDXF's leading headword and transcription (bare, attributed, or first child of <def>) stay
        // out of previews, while transcriptions inside <deftext> or body text remain visible.
        let xdxf = Definition(parts: [.xdxf("<k>cat</k><tr>kat</tr><def>A feline.</def>")])
        #expect(DefinitionRenderer.summary(for: xdxf, word: "cat") == "A feline.")
        let attributedXdxf = Definition(parts: [.xdxf("<k xml:lang=\"en\">cat</k><tr format=\"IPA\">kat</tr><def>A feline, said <tr>kæt</tr>.</def>")])
        #expect(DefinitionRenderer.summary(for: attributedXdxf, word: "cat") == "A feline, said [kæt].")
        let nestedDefXdxf = Definition(parts: [.xdxf("<k>cat</k><def><tr format=\"IPA\">kat</tr><deftext>A feline, said <tr>kæt</tr>.</deftext></def>")])
        #expect(DefinitionRenderer.summary(for: nestedDefXdxf, word: "cat") == "A feline, said [kæt].")
        let deftextTrXdxf = Definition(parts: [.xdxf("<k>cat</k><def><deftext><tr>kat</tr> A feline.</deftext></def>")])
        #expect(DefinitionRenderer.summary(for: deftextTrXdxf, word: "cat") == "[kat] A feline.")
        let wrappedArticleXdxf = Definition(parts: [.xdxf("<ar xml:lang=\"en\"><k>cat</k><def><tr>kat</tr><deftext>A feline.</deftext></def></ar>")])
        #expect(DefinitionRenderer.summary(for: wrappedArticleXdxf, word: "cat") == "A feline.")
        let wrappedDeftextTrXdxf = Definition(parts: [.xdxf("<ar><k>cat</k><def><deftext><tr>kat</tr> A feline.</deftext></def></ar>")])
        #expect(DefinitionRenderer.summary(for: wrappedDeftextTrXdxf, word: "cat") == "[kat] A feline.")
        let commentedXdxf = Definition(parts: [.xdxf("<k>cat</k><!-- note --><def><!-- tr --><tr>kat</tr><deftext>A feline.</deftext></def>")])
        #expect(DefinitionRenderer.summary(for: commentedXdxf, word: "cat") == "A feline.")
        let commentedDeftextTrXdxf = Definition(parts: [.xdxf("<k>cat</k><!-- note --><def><deftext><tr>kat</tr> A feline.</deftext></def>")])
        #expect(DefinitionRenderer.summary(for: commentedDeftextTrXdxf, word: "cat") == "[kat] A feline.")
        let inlineIPADeftextXdxf = Definition(parts: [.xdxf("<k>casa</k><def><deftext><tr>ˈkaza</tr> house</deftext></def>")])
        #expect(DefinitionRenderer.summary(for: inlineIPADeftextXdxf, word: "casa") == "[ˈkaza] house")
        let headerIPADefXdxf = Definition(parts: [.xdxf("<k>casa</k><def><tr>ˈkaza</tr><deftext>house</deftext></def>")])
        #expect(DefinitionRenderer.summary(for: headerIPADefXdxf, word: "casa") == "house")
        // XDXF CDATA contents stay literal text and do not start comments; actual comments still go.
        let cdataCommentXdxf = Definition(parts: [.xdxf("<deftext>Before <![CDATA[<!--]]> after</deftext>")])
        #expect(render(cdataCommentXdxf.parts[0]) == "<div class=\"xdxf\"><span class=\"deftext\">Before &lt;!-- after</span></div>")
        #expect(DefinitionRenderer.plainText(for: cdataCommentXdxf) == "Before <!-- after")
        let cdataLiteralXdxf = Definition(parts: [.xdxf("<deftext>a<![CDATA[<b>x</b> &amp;]]>b<!-- <![CDATA[ -->c</deftext>")])
        #expect(render(cdataLiteralXdxf.parts[0]) == "<div class=\"xdxf\"><span class=\"deftext\">a&lt;b&gt;x&lt;/b&gt; &amp;amp;bc</span></div>")
        #expect(DefinitionRenderer.plainText(for: cdataLiteralXdxf) == "a<b>x</b> &amp;bc")
        // XML processing instructions skip through ?> so `<!--` inside them does not eat later text.
        let piXdxf = Definition(parts: [.xdxf("<deftext>before <?note <!-- ?> after</deftext>")])
        #expect(render(piXdxf.parts[0]) == "<div class=\"xdxf\"><span class=\"deftext\">before  after</span></div>")
        #expect(DefinitionRenderer.plainText(for: piXdxf) == "before  after")
        #expect(DefinitionRenderer.summary(for: Definition(parts: [.xdxf("<?xml version=\"1.0\"?><k>cat</k><def><tr>kat</tr><deftext>A feline.</deftext></def>")]), word: "cat") == "A feline.")
        // Pango skips complete comments before mapping tags, so tags inside comments cannot close them early.
        #expect(render(.pango("<b>a<!-- -<i/>->draft -->b</b>")) == "<div class=\"pango\"><b>ab</b></div>")
        #expect(render(.pango("<i/>plain<br/>next")) == "<div class=\"pango\">plain<br>next</div>")
        // In a body, a browser ignores <head> itself and reads what's in it.
        #expect(render(.html("<head><title>Glossary</title><body><p>A feline.</p></body>")) == "<div class=\"html\"><p>A feline.</p></div>")
        // Empty Pango and XDXF elements format nothing.
        #expect(render(.pango("<b/>plain")) == "<div class=\"pango\">plain</div>")
        #expect(render(.xdxf("<i/>plain")) == "<div class=\"xdxf\">plain</div>")
        #expect(render(.xdxf("<c c=\"red\"/>plain")) == "<div class=\"xdxf\">plain</div>")
        // A wiki link target doesn't span lines (LF, CRLF, or bare CR).
        #expect(!render(.wikiMarkup("[[ice\ncream|see also]]")).contains("href"))
        #expect(!render(.wikiMarkup("[[ice\r\ncream|see also]]")).contains("href"))
        #expect(!render(.wikiMarkup("[[ice\rcream|see also]]")).contains("href"))
        #expect(!render(.wikiMarkup("[[ice\rcream]]")).contains("href"))
        // A comment's "<kref>" isn't a tag.
        #expect(render(.xdxf("<kref k=\"cat\">See <!-- <kref> --> cat</kref>")).contains("<a href=\"bword://cat\">See  cat</a>"))
        // XDXF colours are read with their character references.
        #expect(render(.xdxf("<c c=\"&#114;ed\">fast</c>")).contains("style=\"color:red\""))
        // Plain text is read as written; HTML with its references decoded, under one length rule.
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("[&#712;kaza] house")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("[&#712;kaza] house")])) == "[ˈkaza]")
        let encoded = "/" + String(repeating: "&#601;", count: 78) + "/ x"
        let padded = "/" + String(repeating: "&#00000601;", count: 78) + "/ x"
        let expectedPronunciation = DefinitionRenderer.pronunciation(in: Definition(parts: [.html(encoded)]))
        #expect(expectedPronunciation?.unicodeScalars.count == 80)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html(padded)])) == expectedPronunciation)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/" + String(repeating: "&#00000601;", count: 79) + "/ x")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/" + String(repeating: "ə", count: 79) + "/ x")])) == nil)
        // A label spaced with non-breaking spaces isn't a pronunciation.
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("[&nbsp;UK] colour")])) == nil)
    }

    @Test func dictionariesOwnLookupLinksAreEncodedLikeOurs() {
        #expect(render(.html("<a href=\"bword://Thesaurus:größe\">x</a>")).contains("href=\"bword://Thesaurus%3Agr%C3%B6%C3%9Fe\""))
        #expect(render(.html("<a href=\"bword://caf%C3%A9\">x</a>")).contains("href=\"bword://caf%C3%A9\""))
        #expect(render(.html("<a href=\"BWORD://re:\">x</a>")).contains("href=\"bword://re%3A\""))
    }

    @Test func rareShapesFromRound11() {
        // Non-breaking spaces stay themselves on the page and become spaces in plain text.
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html("a&nbsp;b")])) == "a b")
        // CDATA inside SVG is text, so its "<svg>" doesn't count as nesting.
        #expect(render(.html("<svg><![CDATA[<svg>]]></svg><p>shown</p>")).contains("<p>shown</p>"))
        // A self-closing Pango span styles nothing after it.
        #expect(render(.pango("<span foreground=\"red\"/>x")) == "<div class=\"pango\">x</div>")
        // Misnested elements past the cap: the outer one's end tag ends the inner one too.
        let stale = HTMLSanitizer.clean(String(repeating: "<i>", count: 128) + "<b><u>x</b></u>y")
        #expect(stale.hasSuffix("xy" + String(repeating: "</i>", count: 128)), "\(stale.suffix(40))")
    }

    @Test func convertersReadQuotedValuesAndWeights() {
        #expect(render(.xdxf("<kref k=\"a>b\">label</kref>")).contains("<a href=\"bword://a%3Eb\">label</a>"))
        #expect(render(.xdxf("<kref><b title=\"a>b\">cat</b></kref>")).contains("<a href=\"bword://cat\"><b title=\"a&gt;b\">cat</b></a>"))
        #expect(render(.xdxf("<kref k=\"explicit\"><b title=\"a>b\">cat</b></kref>")).contains("<a href=\"bword://explicit\"><b title=\"a&gt;b\">cat</b></a>"))
        #expect(render(.pango("<span weight=\"light\">x</span>")).contains("style=\"font-weight:300\""))
        #expect(render(.pango("<span weight=\"heavy\">x</span>")).contains("style=\"font-weight:900\""))
        #expect(render(.pango("<span weight=\"bold\">x</span>")).contains("style=\"font-weight:bold\""))
    }

    @Test func wikiLinksKeepTheirTargetsAndEmphasizeTheirText() {
        let html = render(.wikiMarkup("[[a''b'']] and '''bold'''"))
        #expect(html.contains("href=\"bword://a%27%27b%27%27\""), "\(html)")
        #expect(html.contains(">a<i>b</i></a>"))
        #expect(html.contains("<b>bold</b>"))

        // Unmatched emphasis inside a link label stays inside the link and doesn't break later italics.
        #expect(render(.wikiMarkup("[[cat|''cat]] and ''dog''"))
            == "<div class=\"wiki\"><a href=\"bword://cat\">''cat</a> and <i>dog</i></div>")
        #expect(render(.wikiMarkup("''see [[cat]]''"))
            == "<div class=\"wiki\"><i>see <a href=\"bword://cat\">cat</a></i></div>")
    }

    @Test func listsNumberedByTheDictionaryKeepTheirNumbers() {
        #expect(EntryPage.css.contains("ol:is([start], [reversed], [type], :has(> li[value]))"))
        #expect(EntryPage.css.contains("list-style-type: revert-layer !important"))
        #expect(render(.html("<ol start=\"5\"><li value=\"7\">x</li></ol>")).contains("<ol start=\"5\"><li value=\"7\">x</li></ol>"))
    }

    @Test func xdxfLinksAreEscapedOnce() {
        let html = render(.xdxf("<iref href=\"https://example.org/?a=1&amp;b=2\">x</iref>"))
        #expect(html.contains("href=\"https://example.org/?a=1&amp;b=2\""))
        #expect(!html.contains("&amp;amp;"))
    }

    @Test func escapingMatchesQuotesFollowedByCombiningMarks() {
        #expect(HTML.escape("\"\u{301}x") == "&quot;\u{301}x")
        // Kept attribute values too.
        let html = render(.html("<b title='\"\u{301} style=position:fixed'><div>x</div></b>"))
        #expect(html.contains("title=\"&quot;\u{301} style=position:fixed\""), "\(html)")
    }

    @Test func summaryLeavesOutPhoneticParts() {
        let definition = Definition(parts: [.phonetic("rʌn"), .plainText("To move.")])
        #expect(DefinitionRenderer.summary(for: definition, word: "run") == "To move.")
    }

    @Test func plainTextDecodesEntities() {
        let text = DefinitionRenderer.plainText(for: Definition(parts: [.html("a &mdash; &ldquo;b&rdquo; &#x27;c&#39; &#8364; &#128; &#147;d&#148; &#151; &#x80; &#0; &#xD800; &#x110000; &#99999999999; &bogus; &amp;")]))
        #expect(text == "a — “b” 'c' € € “d” — € \u{FFFD} \u{FFFD} \u{FFFD} \u{FFFD} &bogus; &")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/abcdefghijklmnopqrst&#xD800;/ x")])) == "/abcdefghijklmnopqrst\u{FFFD}/")
        // XML inputs keep literal numeric scalar decoding and fallback rather than HTML5 remapping.
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.xdxf("<def>&#128; &#xD800;</def>")])) == "\u{0080} &#xD800;")
    }

    @Test func plainTextSeparatesBlocks() {
        let text = DefinitionRenderer.plainText(for: Definition(parts: [.html("<b>noun</b><ol><li>A fruit.</li></ol>")]))
        #expect(text == "noun\nA fruit.")
    }

    @Test(arguments: [
        ("running", "run"), ("studies", "study"), ("stopped", "stop"), ("liked", "like"),
        ("happier", "happy"), ("boxes", "box"), ("cats", "cat"), ("wolves", "wolf"), ("quickly", "quick"),
    ])
    func englishInflectionsIncludeBaseForm(word: String, base: String) {
        #expect(EnglishInflections.candidates(for: word).contains(base))
    }

    @Test(arguments: [("ring", "re"), ("thing", "the"), ("seed", "see"), ("wing", "we")])
    func twoLettersAreNotAStem(word: String, wrong: String) {
        #expect(!EnglishInflections.candidates(for: word).contains(wrong))
    }

    @Test func entryPageBlocksNetworkAndCollapsesSections() {
        let response = LookupResponse(query: "running", word: "run", results: [
            LookupResult(dictionaryID: id, dictionaryName: "Wiktionary <EN>", languages: DictionaryLanguages(from: "en"), entries: [
                LookupEntry(headword: "run", matchedTerm: "run", isSynonym: false, definition: Definition(parts: [.plainText("to move")])),
            ]),
            LookupResult(dictionaryID: DictionaryID("other"), dictionaryName: "Other", languages: DictionaryLanguages(), entries: [
                LookupEntry(headword: "colour", matchedTerm: "run", isSynonym: true, definition: Definition(parts: [.plainText("x")])),
            ]),
        ])
        let html = EntryPage.html(for: response, options: EntryPage.Options(collapsed: [DictionaryID("other")]))
        #expect(html.contains("default-src 'none'"))
        // Two dictionaries share the height budget.
        #expect(html.contains(EntryPage.heightCap(dictionaries: 2)))
        #expect(EntryPage.heightCap(dictionaries: 2).contains("max-height: 15000000px"))
        #expect(html.contains("Wiktionary &lt;EN&gt;"))
        #expect(html.contains("Showing results for <b>run</b>"))
        #expect(html.contains("<details open><summary><h2>Wiktionary"))
        #expect(html.contains("<details><summary><h2>Other"))
        #expect(html.contains("run → <a href=\"bword://colour\">colour</a>"))
        #expect(html.contains("<div class=\"entries\" lang=\"en\">"))

        // Empty language codes never emit empty `lang=""` attributes.
        let emptyLangResponse = LookupResponse(query: "run", word: "run", results: [
            LookupResult(dictionaryID: id, dictionaryName: "EmptyLang", languages: DictionaryLanguages(from: "", to: ""), entries: [
                LookupEntry(headword: "run", matchedTerm: "run", isSynonym: false, definition: Definition(parts: [.plainText("to move")])),
            ]),
        ])
        let emptyLangHTML = EntryPage.html(for: emptyLangResponse)
        #expect(!emptyLangHTML.contains("lang=\"\""))
        #expect(emptyLangHTML.contains("<h1 class=\"headword\">run</h1>"))
    }

    @Test func summaryIsOneLineWithoutARepeatedHeadword() {
        let definition = Definition(parts: [.html("<p>Pear</p><b>noun</b><ol><li>A sweet fruit.</li><li>  The tree.  </li></ol>")])
        #expect(DefinitionRenderer.summary(for: definition, word: "pear") == "noun · A sweet fruit. · The tree.")
        #expect(DefinitionRenderer.summary(for: definition, word: "apple") == "Pear · noun · A sweet fruit. · The tree.")
        #expect(DefinitionRenderer.summary(for: Definition(parts: []), word: "pear").isEmpty)
    }

    @Test func summaryLeavesOutThePronunciation() {
        let ownLine = Definition(parts: [.phonetic("/pɛə/"), .plainText("noun\nA sweet fruit.")])
        #expect(DefinitionRenderer.summary(for: ownLine, word: "pear") == "noun · A sweet fruit.")

        let leading = Definition(parts: [.plainText("pear\n/pɛə/ noun\nA sweet fruit.")])
        #expect(DefinitionRenderer.summary(for: leading, word: "pear") == "noun · A sweet fruit.")
        #expect(DefinitionRenderer.pronunciation(in: leading) == nil, "Not at the start, so not a header pronunciation")

        // HTML leading pronunciation followed directly by an inline tag stays separated from the gloss,
        // both at the start of an entry and immediately after a repeated headword in the same HTML part.
        let inlineHTMLPron = Definition(parts: [.html("/ɹʌn/<b>To move.</b>")])
        #expect(DefinitionRenderer.summary(for: inlineHTMLPron, word: "run") == "To move.")
        let headwordThenHTMLPron = Definition(parts: [.html("<p>pear</p><p>/pɛə/ noun</p>")])
        #expect(DefinitionRenderer.summary(for: headwordThenHTMLPron, word: "pear") == "noun")
        let headwordThenInlineTagPron = Definition(parts: [.html("<p>pear</p><p>/pɛə/<b>noun</b></p>")])
        #expect(DefinitionRenderer.summary(for: headwordThenInlineTagPron, word: "pear") == "noun")
        let quotedEndTagHeadword = Definition(parts: [.html("<div><span title=\"</div>\">pear</span></div><p>/pɛə/<b>noun</b></p>")])
        #expect(DefinitionRenderer.summary(for: quotedEndTagHeadword, word: "pear") == "noun")
        let separatePartsPron = Definition(parts: [.html("<p>pear</p>"), .html("<p>/pɛə/<b>noun</b></p>")])
        #expect(DefinitionRenderer.summary(for: separatePartsPron, word: "pear") == "noun")

        let notIPA = Definition(parts: [.plainText("[1] A sweet fruit.")])
        #expect(DefinitionRenderer.summary(for: notIPA, word: "pear") == "[1] A sweet fruit.")
    }

    @Test func replacingMatchesPassesGroupsAndKeepsTheRest() {
        let result = "a=1, b=, c=3".replacingMatches(of: "([a-z])=([0-9])?") { groups in
            groups[2].isEmpty ? "\(groups[1])?" : "\(groups[1]):\(groups[2])"
        }
        #expect(result == "a:1, b?, c:3")
        #expect("unchanged".replacingMatches(of: "[0-9]+") { _ in "x" } == "unchanged")
        #expect("bad pattern".replacingMatches(of: "(") { _ in "x" } == "bad pattern")
    }
}
