@testable import DictKit
import Testing

/// Samples are real markup from reader.dict, Wiktionary exports and WikDict.
struct TypesetterTests {
    @Test func readerDictEntry() {
        let html = Typesetter.typeset("""
        /ˌsɛɹ.ənˈdɪp.ɪ.ti/
        <p><b>Noun</b></p><ol><li>(<i>countable</i>) A fortunate discovery.</li><ol style="list-style-type:lower-alpha">\
        <li>Synonyms: chance, luck, luck</li></ol></ol><p><b>Usage Note</b></p><ol><li>Often loose.</li></ol>\
        <p>From <i>Serendip</i> +‎ <i>-ity</i>. Coined by Horace Walpole [from 1754].</p>
        """)
        #expect(html.hasPrefix("<div class=\"pron\"><span class=\"delim\">/</span>ˌsɛɹ.ənˈdɪp.ɪ.ti<span class=\"delim\">/</span></div>"))
        #expect(html.contains("<h4 class=\"pos\">Noun</h4>"))
        #expect(html.contains("<li><span class=\"labels\">(<i>countable</i>)</span> A fortunate discovery."))
        #expect(html.contains("<li class=\"nyms\"><span class=\"nyms-label\">Synonyms</span> <a href=\"bword://chance\">chance</a>, <a href=\"bword://luck\">luck</a></li>"))
        #expect(html.contains("<h4 class=\"section-label\">Usage Note</h4>"))
        #expect(html.contains("<h4 class=\"section-label\">Origin</h4><p class=\"etymology\">From <i>Serendip</i>"))
        #expect(html.contains("<span class=\"note\">[from 1754]</span>"))
    }

    @Test func wiktionaryExportEntry() {
        let html = Typesetter.typeset(
            "<i>adj</i><br><ol><li>(rare, of people) Dexterous.</li></ol><br><i>noun</i><br><ol><li>A happy event.</li></ol>"
        )
        #expect(html == "<h4 class=\"pos\">adj</h4><ol><li><span class=\"labels\">(<i>rare, of people</i>)</span> Dexterous.</li></ol>"
            + "<h4 class=\"pos\">noun</h4><ol><li>A happy event.</li></ol>")
    }

    @Test func leavesUnrecognizedMarkupAlone() {
        let html = "<p>See <b>run</b> (a race).</p><ol><li>Plain sense (with aside).</li></ol>[1]"
        #expect(Typesetter.typeset(html) == html)
    }

    @Test func leavesBlankHeadingsLabelsAndSynonymListsAlone() {
        let html = "<p><b>   </b></p><i>  </i><br><ol><li>(<i>  </i>) text</li><li>Synonyms: , , </li></ol>"
        #expect(Typesetter.typeset(html) == html)
    }

    @Test func leavesStructuralMarkupInsideQuotedAttributesAlone() {
        let html = """
        <div title="<p><b>Noun</b></p>"><p><b>Noun</b></p></div>\
        <div title="<i>verb</i><br><ol>"><i>verb</i><br><ol><li>x</li></ol></div>\
        <div title="<li>(<i>archaic</i>) x</li><li>Synonyms: a, b</li>"><ol><li>(<i>archaic</i>) x</li><li>Synonyms: a, b</li></ol></div>\
        <div title="<p>From Latin.</p>"><p>From Latin.</p></div>\
        <!-- <p><b>Noun</b></p> -->
        """
        let typeset = Typesetter.typeset(html)
        #expect(typeset.contains("title=\"<p><b>Noun</b></p>\"><h4 class=\"pos\">Noun</h4>"))
        #expect(typeset.contains("title=\"<i>verb</i><br><ol>\"><h4 class=\"pos\">verb</h4><ol>"))
        #expect(typeset.contains("title=\"<li>(<i>archaic</i>) x</li><li>Synonyms: a, b</li>\"><ol><li><span class=\"labels\">(<i>archaic</i>)</span> x</li><li class=\"nyms\">"))
        #expect(typeset.contains("title=\"<p>From Latin.</p>\"><h4 class=\"section-label\">Origin</h4><p class=\"etymology\">From Latin.</p>"))
        #expect(typeset.contains("<!-- <p><b>Noun</b></p> -->"))

        let withMarkerPrefix = "<div title=\"\u{E000}DK___0\u{E001}<p><b>Noun</b></p>\"><p><b>Noun</b></p></div>"
        #expect(Typesetter.typeset(withMarkerPrefix) == "<div title=\"\u{E000}DK___0\u{E001}<p><b>Noun</b></p>\"><h4 class=\"pos\">Noun</h4></div>")
        let withVisibleMarkerToken = "<div title=\"slot-zero\">\u{E000}DK0\u{E001}</div><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withVisibleMarkerToken) == "<div title=\"slot-zero\">\u{E000}DK0\u{E001}</div><h4 class=\"pos\">Noun</h4>")

        // Unmatched quotes inside raw-text elements (<style>, <script>) must not swallow later markup,
        // and self-closing raw-text tags inside SVG/MathML must not open a raw-text body.
        let withStyleQuote = "<style>.x::before { content: \"<b title='\"; }</style><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withStyleQuote) == "<style>.x::before { content: \"<b title='\"; }</style><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withStyleQuote)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")

        let withSVGStyle = "<svg><style/></svg><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withSVGStyle) == "<svg><style/></svg><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGStyle)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withSVGStyleCDATA = "<svg><style><![CDATA[</style></svg>]]></style></svg><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withSVGStyleCDATA) == "<svg><style><![CDATA[</style></svg>]]></style></svg><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGStyleCDATA)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withSVGForeignObjectStyle = "<svg><foreignObject><style></svg></style></foreignObject></svg><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withSVGForeignObjectStyle)
            == "<svg><foreignObject><style></svg></style></foreignObject></svg><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGForeignObjectStyle)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withSVGForeignObjectCDATA = "<svg><foreignObject><![CDATA[><style>]]></foreignObject></svg><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withSVGForeignObjectCDATA)
            == "<svg><foreignObject><![CDATA[><style>]]></foreignObject></svg><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGForeignObjectCDATA)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withSVGForeignObjectHTMLChild = "<svg><foreignObject><div><![CDATA[><style>x</style>]]></div></foreignObject></svg><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withSVGForeignObjectHTMLChild)
            == "<svg><foreignObject><div><![CDATA[><style>x</style>]]></div></foreignObject></svg><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGForeignObjectHTMLChild)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withMathAnnotationHTML = "<math><annotation-xml encoding=\"text/html\"><style></math></style></annotation-xml></math><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withMathAnnotationHTML)
            == "<math><annotation-xml encoding=\"text/html\"><style></math></style></annotation-xml></math><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withMathAnnotationHTML)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withMathAnnotationSemicolonless = "<math><annotation-xml encoding=\"text&#47html\"><style></math></style></annotation-xml></math><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withMathAnnotationSemicolonless)
            == "<math><annotation-xml encoding=\"text&#47html\"><style></math></style></annotation-xml></math><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withMathAnnotationSemicolonless)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withMathAnnotationCDATA = "<math><annotation-xml encoding=\"application/xhtml+xml\"><![CDATA[><style>]]></annotation-xml></math><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withMathAnnotationCDATA)
            == "<math><annotation-xml encoding=\"application/xhtml+xml\"><![CDATA[><style>]]></annotation-xml></math><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withMathAnnotationCDATA)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withSVGBreakout = "<svg><p><b>Noun</b></p>"
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGBreakout)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        // Structural passes (like dating notes) leave foreign subtrees alone while still formatting
        // genuine HTML breakout content after them.
        let withSVGDatingNote = "<svg><text>[from 1754] note</text></svg><p>Gloss</p>"
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGDatingNote)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><p>Gloss</p></div>")
        #expect(DefinitionRenderer.plainText(for: Definition(parts: [.html(withSVGDatingNote)])) == "Gloss")
        let withSVGBreakoutNote = "<svg><p>[from 1754] Gloss</p>"
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withSVGBreakoutNote)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><p><span class=\"note\">[from 1754]</span> Gloss</p></div>")
        #expect(Typesetter.typeset("<math><title/></math><p><b>Verb</b></p>") == "<math><title/></math><h4 class=\"pos\">Verb</h4>")
        #expect(Typesetter.typeset("<style/>.x { content: \"<b title='\"; }</style><p><b>Noun</b></p>")
            == "<style/>.x { content: \"<b title='\"; }</style><h4 class=\"pos\">Noun</h4>")
        // End-tag attribute quotes are skipped whole so `><style>` inside them doesn't start a raw-text body.
        let withEndTagQuote = "<div>x</div title=\"><style>\"><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withEndTagQuote) == "<div>x</div title=\"><style>\"><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withEndTagQuote)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><div>x</div><h4 class=\"pos\">Noun</h4></div>")

        // Bogus declarations end at the first `>`, and unquoted apostrophes on raw-text end tags don't leak.
        let withBogusDecl = "<!bogus <style><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withBogusDecl) == "<!bogus <style><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withBogusDecl)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withInvalidEndTag = "</_ <style><p><b>Noun</b></p>"
        #expect(Typesetter.typeset(withInvalidEndTag) == "</_ <style><h4 class=\"pos\">Noun</h4>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withInvalidEndTag)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"pos\">Noun</h4></div>")
        let withRawEndApostrophe = "<style>x</style data-x=a'b><div title=\"<p><b>Verb</b></p>\"><p><b>Noun</b></p></div>"
        #expect(Typesetter.typeset(withRawEndApostrophe)
            == "<style>x</style data-x=a'b><div title=\"<p><b>Verb</b></p>\"><h4 class=\"pos\">Noun</h4></div>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html(withRawEndApostrophe)]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><div title=\"&lt;p&gt;&lt;b&gt;Verb&lt;/b&gt;&lt;/p&gt;\"><h4 class=\"pos\">Noun</h4></div></div>")

        // Synonyms deduplicate by decoded lookup word while preserving the first HTML spelling as label.
        #expect(Typesetter.typeset("<li>Synonyms: café, caf&eacute;, Café</li>")
            == "<li class=\"nyms\"><span class=\"nyms-label\">Synonyms</span> <a href=\"bword://caf%C3%A9\">café</a></li>")
        #expect(Typesetter.typeset("<li>Synonyms: caf&eacute;, café</li>")
            == "<li class=\"nyms\"><span class=\"nyms-label\">Synonyms</span> <a href=\"bword://caf%C3%A9\">caf&eacute;</a></li>")
        #expect(Typesetter.typeset("<li>Synonyms: caf&eacute</li>")
            == "<li class=\"nyms\"><span class=\"nyms-label\">Synonyms</span> <a href=\"bword://caf%C3%A9\">caf&eacute</a></li>")
        #expect(Typesetter.typeset("<li>Synonyms: luck, &#32;luck, &#32;</li>")
            == "<li class=\"nyms\"><span class=\"nyms-label\">Synonyms</span> <a href=\"bword://luck\">luck</a></li>")

        // Dating-note introducers require a word boundary, and existing Origin/Etymology headings aren't duplicated.
        #expect(Typesetter.typeset("<p>[fromage] and [from 1754]</p>")
            == "<p>[fromage] and <span class=\"note\">[from 1754]</span></p>")
        #expect(Typesetter.typeset("<p><b>Origin</b></p><p>From Latin.</p>")
            == "<h4 class=\"section-label\">Origin</h4><p class=\"etymology\">From Latin.</p>")
        #expect(Typesetter.typeset("<p><b>Origin</b></p><!-- source --><p>From Latin.</p>")
            == "<h4 class=\"section-label\">Origin</h4><!-- source --><p class=\"etymology\">From Latin.</p>")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html("<p><b>Origin</b></p><!-- source --><p>From Latin.</p>")]), dictionaryID: DictionaryID("wikt"))
            == "<div class=\"html\"><h4 class=\"section-label\">Origin</h4><p class=\"etymology\">From Latin.</p></div>")
        #expect(Typesetter.typeset("<p><b>Or&#105;gin</b></p><p>From Latin.</p>")
            == "<h4 class=\"section-label\">Or&#105;gin</h4><p class=\"etymology\">From Latin.</p>")
        #expect(Typesetter.typeset("<p><b>Etymology</b></p><p>From Greek.</p>")
            == "<h4 class=\"section-label\">Etymology</h4><p class=\"etymology\">From Greek.</p>")
        #expect(Typesetter.typeset("<p><b>\nUsage Note\n</b></p>")
            == "<h4 class=\"section-label\">Usage Note</h4>")
        #expect(Typesetter.typeset("<p><b>Usage\nNote</b></p>")
            == "<h4 class=\"section-label\">Usage\nNote</h4>")
        #expect(Typesetter.typeset("<p><b>Usage&nbsp;Note</b></p>")
            == "<h4 class=\"section-label\">Usage&nbsp;Note</h4>")
        #expect(Typesetter.typeset("<P><B>Usage Note</B></P>")
            == "<h4 class=\"section-label\">Usage Note</h4>")
        #expect(Typesetter.typeset("<I>noun</I><BR><OL><LI>(<I>rare</I>) A.</LI></OL>")
            == "<h4 class=\"pos\">noun</h4><OL><li><span class=\"labels\">(<i>rare</i>)</span> A.</LI></OL>")
        #expect(Typesetter.typeset("<i>noun</i><br><ol-example>Example</ol-example>")
            == "<i>noun</i><br><ol-example>Example</ol-example>")
        #expect(Typesetter.typeset("<i>noun</i><br><ol start=\"2\"><li>A.</li></ol>")
            == "<h4 class=\"pos\">noun</h4><ol start=\"2\"><li>A.</li></ol>")
        #expect(Typesetter.typeset("<li>(<i>rare) A fortunate discovery.</i></li>")
            == "<li>(<i>rare) A fortunate discovery.</i></li>")
        #expect(Typesetter.typeset("<li>(A &am<i>p;</i> label) gloss</li>")
            == "<li><span class=\"labels\">(<i>A &amp;amp; label</i>)</span> gloss</li>")
        #expect(Typesetter.typeset("<li>(A &amp; B) gloss</li>")
            == "<li><span class=\"labels\">(<i>A &amp; B</i>)</span> gloss</li>")
        #expect(Typesetter.typeset("<li>(&alpha;-type) Example.</li>")
            == "<li><span class=\"labels\">(<i>α-type</i>)</span> Example.</li>")
        #expect(Typesetter.typeset("<li>(<i>&alpha;</i>-type) Example.</li>")
            == "<li><span class=\"labels\">(<i>α-type</i>)</span> Example.</li>")
        #expect(Typesetter.typeset("<li>(&copy 2026) gloss</li>")
            == "<li><span class=\"labels\">(<i>© 2026</i>)</span> gloss</li>")
        #expect(Typesetter.typeset("<p>\nFrom Latin.</p>")
            == "<h4 class=\"section-label\">Origin</h4><p class=\"etymology\">\nFrom Latin.</p>")
    }

    @Test(arguments: [
        ("/ˈhæpi/ joy", "/ˈhæpi/"),
        ("/abcd/ gloss", "/abcd/"),
        ("[ˈkaza] house", "[ˈkaza]"),
        ("[kɑːt] cat", "[kɑːt]"),
        ("[pʰɪn] pin", "[pʰɪn]"),
        ("[t͡ʃa] tea", "[t͡ʃa]"),
        ("[θɪŋ] thing", "[θɪŋ]"),
        ("[Régional] une expression", nil),
        ("[Re\u{0301}gional] une expression", nil),
        ("[péjoratif] sens", nil),
        ("[Français] mot", nil),
        ("[βιβλίο] book", nil),
        ("/ab\ncd/ gloss", nil),
        ("/ab\rcd/ gloss", nil),
        ("/ab\u{2028}cd/ gloss", nil),
        ("[ˈka\rza] house", nil),
        ("[1] footnote", nil),
        ("/usr/bin/ path", nil),
        ("plain words", nil),
    ])
    func findsPronunciation(text: String, expected: String?) {
        #expect(Typesetter.leadingPronunciation(in: text) == expected)
        #expect(Typesetter.leadingPronunciation(in: text, isHTML: true) == expected)
    }

    @Test func pronunciationForTheHeader() {
        let definition = Definition(parts: [.html("/ɹʌn/\n<p><b>Verb</b></p>")])
        #expect(DefinitionRenderer.pronunciation(in: definition) == "/ɹʌn/")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/ɹʌn/&#32;To move.")])) == "/ɹʌn/")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/ɹʌn/&nbsp;To move.")])) == "/ɹʌn/")
        let entitySpaceParagraph = Definition(parts: [.html("<p>/ɹʌn/&#32;</p><p>Move.</p>")])
        #expect(DefinitionRenderer.pronunciation(in: entitySpaceParagraph) == "/ɹʌn/")
        #expect(DefinitionRenderer.html(for: entitySpaceParagraph, dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\"><p>Move.</p></div>")
        let entityTextParagraph = Definition(parts: [.html("<p class=\"entry\">/ɹʌn/&#32;&mdash; Move.</p>")])
        #expect(DefinitionRenderer.html(for: entityTextParagraph, dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\"><p class=\"entry\">&mdash; Move.</p></div>")
        let omittedCloseParagraph = Definition(parts: [.html("<p>/ɹʌn/<p>Move.</p>")])
        #expect(DefinitionRenderer.pronunciation(in: omittedCloseParagraph) == "/ɹʌn/")
        #expect(DefinitionRenderer.html(for: omittedCloseParagraph, dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\"><p>Move.</p></div>")
        let unclosedEOFParagraph = Definition(parts: [.html("<p>/ɹʌn/")])
        #expect(DefinitionRenderer.html(for: unclosedEOFParagraph, dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\"></div>")
        let inlineContentParagraph = Definition(parts: [.html("<p class=\"entry\">/ɹʌn/ To move.</p>")])
        #expect(DefinitionRenderer.html(for: inlineContentParagraph, dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\"><p class=\"entry\">To move.</p></div>")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/ɹʌn/&#65;To move.")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/ɹʌn/To move.")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/ab&#x2028;cd/ gloss")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/ab&#10;cd/ gloss")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/abcd&#10efgh/ gloss")])) == nil)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("/k&aelig t/ gloss")])) == "/kæ t/")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("/abcd&#10efgh/ gloss")])) == "/abcd&#10efgh/")
        // Leading HTML whitespace references precede a pronunciation in HTML, but stay literal in plain text.
        let leadingEntityPron = Definition(parts: [.html("&nbsp;/ɹʌn/ To move.")])
        #expect(DefinitionRenderer.pronunciation(in: leadingEntityPron) == "/ɹʌn/")
        #expect(DefinitionRenderer.html(for: leadingEntityPron, dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\">To move.</div>")
        #expect(DefinitionRenderer.summary(for: leadingEntityPron, word: "run") == "To move.")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("&#32;/ɹʌn/ To move.")])) == "/ɹʌn/")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("<p>&nbsp;/ɹʌn/</p><p>To move.</p>")])) == "/ɹʌn/")
        #expect(DefinitionRenderer.html(for: Definition(parts: [.html("<p>&nbsp;/ɹʌn/</p><p>To move.</p>")]), dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\"><p>To move.</p></div>")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("&nbsp;/ɹʌn/ To move.")])) == nil)
        // Entity-encoded delimiters work in HTML definitions, while plain-text stays literal.
        let entityDelimiters = Definition(parts: [.html("&#47;ɹʌn&#47; To move.")])
        #expect(DefinitionRenderer.pronunciation(in: entityDelimiters) == "/ɹʌn/")
        #expect(DefinitionRenderer.html(for: entityDelimiters, dictionaryID: DictionaryID("wikt"), hidesPronunciation: true)
            == "<div class=\"html\">To move.</div>")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("&sol;ɹʌn&sol; To move.")])) == "/ɹʌn/")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.html("&#91;&#712;kaza&#93; house")])) == "[ˈkaza]")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("&#47;ɹʌn&#47; To move.")])) == nil)
        // Marker nonces have fixed width (16 hex digits) so placeholder lengths are deterministic.
        let marker = HTML.uniqueMarker(prefix: "\u{E000}DK", absentFrom: [])
        #expect(marker.count == "\u{E000}DK".utf8.count + 17)
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.phonetic("rʌn")])) == "rʌn")
        #expect(DefinitionRenderer.pronunciation(in: Definition(parts: [.plainText("no ipa")])) == nil)
    }

    @Test func headerShowsWordAndPronunciationOnce() {
        let response = LookupResponse(query: "run", word: "run", results: [
            LookupResult(dictionaryID: DictionaryID("a"), dictionaryName: "A", languages: DictionaryLanguages(), entries: [
                LookupEntry(headword: "run", matchedTerm: "run", isSynonym: false,
                            definition: Definition(parts: [.html("/ɹʌn/\n<p><b>Verb</b></p><ol><li>To move.</li></ol>")])),
            ]),
            LookupResult(dictionaryID: DictionaryID("b"), dictionaryName: "B", languages: DictionaryLanguages(), entries: [
                LookupEntry(headword: "run", matchedTerm: "run", isSynonym: false,
                            definition: Definition(parts: [.html("/rʌn/ <i>verb</i><br><ol><li>Go fast.</li></ol>")])),
            ]),
        ])
        let html = EntryPage.html(for: response)
        #expect(html.contains("<header class=\"entry-header\"><h1 class=\"headword\">run</h1><div class=\"header-pron\"><span class=\"delim\">/</span>ɹʌn<span class=\"delim\">/</span></div></header>"))
        #expect(html.components(separatedBy: "ɹʌn").count == 2, "Shown once, in the header")
        #expect(html.contains("<div class=\"html\"><h4 class=\"pos\">Verb</h4>"))
        #expect(html.contains("rʌn"), "Other dictionaries keep their own pronunciation")

        // Matching by result index keeps a later section's pronunciation even when IDs collide.
        let duplicateIDs = LookupResponse(query: "run", word: "run", results: [
            LookupResult(dictionaryID: DictionaryID("dup"), dictionaryName: "First", languages: DictionaryLanguages(), entries: [
                LookupEntry(headword: "run", matchedTerm: "run", isSynonym: false,
                            definition: Definition(parts: [.html("/ɹʌn/ To move.")])),
            ]),
            LookupResult(dictionaryID: DictionaryID("dup"), dictionaryName: "Second", languages: DictionaryLanguages(), entries: [
                LookupEntry(headword: "run", matchedTerm: "run", isSynonym: false,
                            definition: Definition(parts: [.html("/rʌn/ Go fast.")])),
            ]),
        ])
        let dupHTML = EntryPage.html(for: duplicateIDs)
        #expect(dupHTML.components(separatedBy: "ɹʌn").count == 2)
        #expect(dupHTML.contains("rʌn"))
    }
}
