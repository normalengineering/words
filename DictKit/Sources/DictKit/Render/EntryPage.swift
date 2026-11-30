import Foundation

/// Builds the HTML page for an entry: a large headword, then one collapsible section per
/// dictionary. The stylesheet is tuned for legibility: Dynamic Type, contrast-checked colours,
/// hanging sense numbers, and a clear hierarchy of headword, part of speech, senses and notes.
public enum EntryPage {
    public struct Options: Sendable, Hashable {
        public var showsHeadword: Bool
        public var collapsed: Set<DictionaryID>

        public init(showsHeadword: Bool = true, collapsed: Set<DictionaryID> = []) {
            self.showsHeadword = showsHeadword
            self.collapsed = collapsed
        }
    }

    /// Blocks every network load; only bundled styles, data URIs and dictionary resources render.
    static let contentSecurityPolicy =
        "default-src 'none'; img-src \(DefinitionRenderer.resourceScheme): data:; " +
        "media-src \(DefinitionRenderer.resourceScheme): data:; style-src 'unsafe-inline'; font-src data:; " +
        "base-uri 'none'; form-action 'none'"

    public static func html(for response: LookupResponse, options: Options = Options()) -> String {
        var body = ""
        // The first pronunciation goes under the headword, and is dropped from its section.
        let pronunciation: (index: Int, text: String)? = options.showsHeadword
            ? response.results.enumerated().lazy.compactMap { index, result in
                result.entries.first
                    .flatMap { DefinitionRenderer.pronunciation(in: $0.definition) }
                    .map { (index: index, text: $0) }
            }.first
            : nil
        if options.showsHeadword {
            let language = response.results.first?.languages.from
                .flatMap { $0.isEmpty ? nil : " lang=\"\(HTML.escape($0))\"" } ?? ""
            body += "<header class=\"entry-header\"><h1 class=\"headword\"\(language)>\(HTML.escape(response.word))</h1>"
            if let pronunciation {
                body += "<div class=\"header-pron\">\(Typesetter.pronunciationHTML(pronunciation.text))</div>"
            }
            body += "</header>"
        }
        if response.resolvedFromInflection {
            body += "<p class=\"inflection\">Showing results for <b>\(HTML.escape(response.word))</b></p>"
        }
        for (index, result) in response.results.enumerated() {
            body += section(
                for: result,
                word: response.word,
                isOpen: !options.collapsed.contains(result.dictionaryID),
                hidesFirstPronunciation: pronunciation?.index == index
            )
        }
        return page(body: body, dictionaries: response.results.count)
    }

    public static func message(_ text: String) -> String {
        page(body: "<p class=\"message\">\(HTML.escape(text))</p>", dictionaries: 0)
    }

    private static func section(
        for result: LookupResult,
        word: String,
        isOpen: Bool,
        hidesFirstPronunciation: Bool
    ) -> String {
        let entries = result.entries.enumerated().map { index, entry in
            var html = "<article class=\"entry\">"
            // The page already shows the word large; only variants ("Casa" under "casa") get a heading.
            if entry.headword != word {
                html += "<h3 class=\"entry-headword\">\(HTML.escape(entry.headword))</h3>"
            }
            if entry.isSynonym, entry.headword != entry.matchedTerm {
                html += "<p class=\"note\">\(HTML.escape(entry.matchedTerm)) → <a href=\"\(DefinitionRenderer.lookupLink(for: entry.headword))\">\(HTML.escape(entry.headword))</a></p>"
            }
            html += DefinitionRenderer.html(
                for: entry.definition,
                dictionaryID: result.dictionaryID,
                hidesPronunciation: hidesFirstPronunciation && index == 0
            )
            return html + "</article>"
        }.joined()

        return """
        <section class="dictionary" id="\(HTML.escape(result.dictionaryID.rawValue))">
        <details\(isOpen ? " open" : "")><summary><h2>\(HTML.escape(result.dictionaryName))</h2></summary>
        <div class="entries"\(languageAttribute(result.languages))>\(entries)</div>
        </details>
        </section>
        """
    }

    /// Definitions are in the "to" language; tagging it picks the right fonts for CJK and others.
    private static func languageAttribute(_ languages: DictionaryLanguages) -> String {
        guard let code = languages.to ?? languages.from, !code.isEmpty else { return "" }
        return " lang=\"\(HTML.escape(code))\""
    }

    /// The height every dictionary's entries together may reach, below the ~33.5M px a browser can
    /// lay out.
    static let heightBudget = 30_000_000

    /// Sizes that each look small can multiply (a 9999px font on a 9999 line height, a tall image,
    /// nested percentages) past the height a browser can lay out, leaving later dictionaries out of
    /// reach. Each dictionary gets its share of the budget, far more than a real entry needs even
    /// at the largest text size. The padding, taken back by the margin, keeps accents on the first
    /// line from being clipped.
    static func heightCap(dictionaries: Int) -> String {
        ".entries { max-height: \(heightBudget / max(1, dictionaries))px; overflow-y: clip; padding-top: .25em; margin-top: -.25em; }"
    }

    private static func page(body: String, dictionaries: Int) -> String {
        """
        <!doctype html>
        <html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy)">
        <style>\(css)\(heightCap(dictionaries: dictionaries))</style>
        </head><body><main>\(body)</main></body></html>
        """
    }

    /// Colours are opaque and checked against WCAG AA (4.5:1) on white and black; iOS's own
    /// secondary grey (3.4:1) and link blue (4:1) fall short on white. Text sizes use Dynamic
    /// Type keywords so they follow the user's setting live.
    static let css = """
    :root { color-scheme: light dark;
      --fg: #000; --fg2: #545458; --fg3: #6C6C70; --rule: rgba(60,60,67,.29); --link: #0066CC; --fill: rgba(118,118,128,.12); }
    @media (prefers-color-scheme: dark) { :root {
      --fg: #FFF; --fg2: #A1A1A6; --fg3: #8D8D93; --rule: rgba(84,84,88,.65); --link: #0A84FF; --fill: rgba(118,118,128,.24); } }
    @media (prefers-contrast: more) { :root { --fg2: #3A3A3C; --fg3: #48484A; --rule: rgba(60,60,67,.6); --link: #0040DD; } }
    @media (prefers-contrast: more) and (prefers-color-scheme: dark) { :root {
      --fg2: #D1D1D6; --fg3: #C7C7CC; --rule: rgba(84,84,88,.9); --link: #409CFF; } }

    html { font: -apple-system-body; -webkit-text-size-adjust: 100%; }
    body { margin: 0; padding: 4px max(20px, env(safe-area-inset-right)) 56px max(20px, env(safe-area-inset-left));
      color: var(--fg); background: transparent; line-height: 1.5; text-wrap: pretty;
      hanging-punctuation: first allow-end; hyphens: manual; overflow-wrap: break-word;
      -webkit-tap-highlight-color: transparent; }
    main { max-width: 30em; margin-inline: auto; }
    a { color: var(--link); text-decoration-line: underline; text-decoration-thickness: .06em;
      text-underline-offset: .2em; text-decoration-skip-ink: auto; }
    b, strong { font-weight: 600; }
    p { margin: .5em 0; }

    /* Headword and pronunciation */
    .entry-header { margin: 6px 0 2px; }
    .headword { font: -apple-system-title1; font-family: ui-serif, serif; font-weight: 700; line-height: 1.15;
      margin: 0; text-wrap: balance; }
    .pron, .header-pron { font-family: system-ui, -apple-system, Arial, sans-serif; font-style: normal; color: var(--fg2); }
    .header-pron { margin-top: .2em; }
    .pron { margin: 0 0 .4em; }
    .delim { color: var(--fg3); }
    .inflection, .message { font: -apple-system-subheadline; color: var(--fg2); margin: .9em 0 0; }
    .message { text-align: center; margin-top: 40px; }

    /* One section per dictionary */
    section.dictionary { margin-top: 1.75em; }
    summary { list-style: none; display: flex; align-items: center; gap: 8px; padding-bottom: .4em;
      border-bottom: .5px solid var(--rule); margin-bottom: .8em; cursor: default; }
    summary::-webkit-details-marker { display: none; }
    summary h2 { font: -apple-system-footnote; font-weight: 600; text-transform: uppercase; letter-spacing: .06em;
      color: var(--fg2); margin: 0; flex: 1; }
    summary::after { content: ""; width: 7px; height: 7px; margin-right: 4px; border-right: 2px solid var(--fg3);
      border-bottom: 2px solid var(--fg3); transform: translateY(-2px) rotate(45deg); transition: transform .2s; }
    details:not([open]) > summary { margin-bottom: 0; }
    details:not([open]) > summary::after { transform: rotate(-45deg); }
    .entry + .entry { margin-top: 1.5em; padding-top: 1.25em; border-top: .5px solid var(--rule); }
    .entry-headword { font: -apple-system-title3; font-family: ui-serif, serif; font-weight: 600; margin: 0 0 .3em; }
    .note { font: -apple-system-footnote; color: var(--fg3); }
    .entries > .entry > .note { margin: 0 0 .5em; }
    /* A dictionary's own positioned or oversized markup stays inside its definition. The inline
       padding, taken back by the margin, leaves room for hanging punctuation. */
    .html, .pango, .xdxf { contain: layout; overflow: auto; padding-inline: .5em; margin-inline: -.5em; }
    .html > :first-child, .pango > :first-child, .xdxf > :first-child { margin-top: 0; }

    /* Part of speech and section labels */
    .html .pos { font: -apple-system-headline; color: var(--fg2); margin: 1.5em 0 .3em; }
    .html > .pos:first-child, .html .pron + .pos { margin-top: .2em; }
    .html .pos::first-letter { text-transform: uppercase; }
    .html .section-label { font: -apple-system-subheadline; font-weight: 600; font-variant-caps: all-small-caps;
      letter-spacing: .04em; color: var(--fg2); margin: 1.6em 0 .5em; padding-bottom: .25em;
      border-bottom: .5px solid var(--rule); }
    font.grammar, .gr, .pos-inline { font: -apple-system-subheadline; font-weight: 600; color: var(--fg2) !important; }

    /* Senses: hanging numbers 1, a, i, each level with its own counter */
    .html ol, .xdxf ol { list-style: none !important; margin: .25em 0 0; padding: 0; counter-reset: sense; }
    .html ol ol, .xdxf ol ol { counter-reset: subsense; margin: .35em 0 0 1.75em; }
    .html ol ol ol, .xdxf ol ol ol { counter-reset: subsubsense; }
    .html li > ol, .xdxf li > ol { margin-left: 0; }
    .html ol > li, .xdxf ol > li { counter-increment: sense; position: relative; padding-left: 1.75em; margin: 0; }
    .html ol ol > li, .xdxf ol ol > li { counter-increment: subsense; }
    .html ol ol ol > li, .xdxf ol ol ol > li { counter-increment: subsubsense; }
    .html ol > li::before, .xdxf ol > li::before { content: counter(sense); position: absolute; left: 0; width: 1.2em;
      text-align: right; font-weight: 600; font-variant-numeric: tabular-nums; color: var(--fg2); }
    .html ol ol > li::before, .xdxf ol ol > li::before { content: counter(subsense, lower-alpha); }
    .html ol ol ol > li::before, .xdxf ol ol ol > li::before { content: counter(subsubsense, lower-roman); }
    .html ol > li + li, .html ol > ol + li, .xdxf ol > li + li { margin-top: .65em; }
    .html ol ol > li + li, .html ol ol > ol + li { margin-top: .3em; }
    .html ol > li:only-of-type, .xdxf ol > li:only-of-type { padding-left: 0; }
    .html ol > li:only-of-type::before, .xdxf ol > li:only-of-type::before { content: none; }
    /* Lists the dictionary numbers itself (start, reversed, value, type) keep the browser's own
       numbers, in the style their type asks for. */
    .html ol:is([start], [reversed], [type], :has(> li[value])), .xdxf ol:is([start], [reversed], [type], :has(> li[value])) {
      list-style-type: revert-layer !important; padding-left: 1.75em; }
    .html ol:is([start], [reversed], [type], :has(> li[value])) > li, .xdxf ol:is([start], [reversed], [type], :has(> li[value])) > li {
      padding-left: 0; }
    .html ol:is([start], [reversed], [type], :has(> li[value])) > li::before, .xdxf ol:is([start], [reversed], [type], :has(> li[value])) > li::before {
      content: none; }
    ul { padding-left: 1.25em; margin: .4em 0; }
    li::marker { color: var(--fg3); }

    /* Within a sense */
    .labels { font: -apple-system-subheadline; color: var(--fg3); }
    .labels i { font-style: italic; }
    .html li.nyms { counter-increment: none; padding-left: 0; font: -apple-system-subheadline; line-height: 1.5;
      color: var(--fg2); margin-top: .3em; }
    .html li.nyms::before { content: none; }
    .nyms-label { font-weight: 600; font-variant-caps: all-small-caps; letter-spacing: .04em; margin-right: .3em; }
    .ex, .example, .html dd, blockquote { display: block; color: var(--fg2); font-style: normal; margin: .3em 0 0;
      padding-inline-start: .75em; border-inline-start: 2px solid var(--rule); }
    .etymology { font: -apple-system-subheadline; line-height: 1.5; color: var(--fg2); margin: .2em 0 0; }
    .tr, .phonetic { color: var(--fg2); font-family: system-ui, Arial, sans-serif; }
    .k { font-weight: 600; }
    .co, .pos-note { color: var(--fg2); }
    abbr { font-style: italic; text-decoration: none; color: var(--fg2); }

    /* Dictionaries that hard-code colours (often grey on white) would fail contrast in dark
       mode; map them to the secondary text colour. */
    .html [style*="color"], .html font[color], .xdxf [style*="color"], .pango [style*="color"] { color: var(--fg2) !important; }
    .html [style*="background"] { background: none !important; }

    /* Headings and media inside dictionary HTML */
    .html h1, .html h2, .html h3 { font: -apple-system-headline; margin: 1em 0 .3em; }
    .html h4, .html h5, .html h6 { font: -apple-system-subheadline; font-weight: 600; margin: .8em 0 .2em; }
    img { max-width: 100%; height: auto; }
    audio { width: 100%; margin: 6px 0; }
    table { border-collapse: collapse; display: block; max-width: 100%; overflow-x: auto; }
    td, th { border: .5px solid var(--rule); padding: 4px 6px; }
    code, tt, pre { font-family: ui-monospace, monospace; font-size: .9em; }
    pre { white-space: pre-wrap; background: var(--fill); padding: 8px; border-radius: 8px; }
    :lang(ar), :lang(fa), :lang(ur), :lang(hi), :lang(bn), :lang(th), :lang(my) { line-height: 1.7; }
    """
}
