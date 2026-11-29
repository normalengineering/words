import Foundation

/// Recognizes the structure real dictionaries put in their HTML and tags it with classes the
/// entry page styles: pronunciation, part of speech, sense labels, synonyms, notes, usage and
/// etymology sections. Everything it doesn't recognize passes through unchanged.
///
/// The patterns come from the markup of the dictionaries in the catalog: reader.dict writes
/// `<p><b>Noun</b></p>` and a leading `/ɹʌn/`; Wiktionary exports write `<i>noun</i><br>`;
/// both start senses with labels like `(<i>intransitive</i>)`.
enum Typesetter {
    static func typeset(_ html: String) -> String {
        var html = leadingPronunciation(html)
        let masked = maskTagAttributesAndComments(html)
        html = masked.html
        html = headings(html)
        html = inlinePartsOfSpeech(html)
        html = senseLabels(html)
        html = synonymLines(html)
        html = datingNotes(html)
        html = etymology(html)
        return unmask(html, marker: masked.marker, values: masked.values)
    }

    /// The pronunciation a definition starts with, such as `/ˈhæpi/` or `[ˈkaza]`. In HTML it's
    /// read with its character references decoded.
    static func leadingPronunciation(in text: String, isHTML: Bool = false) -> String? {
        guard let range = leadingPronunciationRange(in: text[...], isHTML: isHTML) else { return nil }
        return String(text[range])
    }

    private static func leadingPronunciationRange(in slice: Substring, isHTML: Bool) -> Range<Substring.Index>? {
        if isHTML {
            let body = stripLeadingHTMLWhitespace(slice)
            guard body.startIndex < body.endIndex else { return nil }
            let first = nextHTMLUnit(in: body, from: body.startIndex)
            guard !first.isRawTagOrBreak, first.decoded == "/" || first.decoded == "[" else { return nil }
            let closer = first.decoded == "/" ? "/" : "]"
            var cursor = first.next
            var inner = ""
            var innerScalarCount = 0
            while cursor < body.endIndex {
                let unit = nextHTMLUnit(in: body, from: cursor)
                if unit.isRawTagOrBreak { return nil }
                if unit.decoded == closer {
                    guard !inner.isEmpty else { return nil }
                    let end = unit.next
                    guard hasPronunciationBoundary(at: body[end...]) else { return nil }
                    let reading = first.decoded + inner + closer
                    // A pronunciation's worth, on a single line, as the header takes: 80 scalars.
                    guard !reading.contains(where: \.isNewline),
                          reading.unicodeScalars.prefix(81).count <= 80,
                          isPhonetic(reading)
                    else { return nil }
                    return body.startIndex ..< end
                }
                if unit.decoded.contains(where: \.isNewline) { return nil }
                innerScalarCount += unit.decoded.unicodeScalars.count
                // Opener + 78 inner scalars + closer = 80 scalars maximum.
                if innerScalarCount > 78 { return nil }
                inner += unit.decoded
                cursor = unit.next
            }
            return nil
        }
        // Must stand alone: followed by whitespace, a tag or the end (so "/usr/bin/" isn't IPA).
        let text = String(slice)
        let pattern = "^\\s*(/[^/<>\\n\\r]{1,800}/|\\[[^\\]<>\\n\\r]{1,800}\\])(?=\\s|<|$)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(found.range(at: 1), in: text)
        else { return nil }
        let match = String(text[range])
        guard !match.contains(where: \.isNewline),
              match.unicodeScalars.prefix(81).count <= 80,
              isPhonetic(match)
        else { return nil }
        let lowerOffset = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
        let upperOffset = text.utf8.distance(from: text.startIndex, to: range.upperBound)
        let start = slice.utf8.index(slice.startIndex, offsetBy: lowerOffset)
        let end = slice.utf8.index(slice.startIndex, offsetBy: upperOffset)
        return start ..< end
    }

    private static func hasPronunciationBoundary(at rest: Substring) -> Bool {
        guard let firstScalar = rest.unicodeScalars.first else { return true }
        if firstScalar == "<" || CharacterSet.whitespacesAndNewlines.contains(firstScalar) { return true }
        guard firstScalar == "&" else { return false }
        let unit = nextHTMLUnit(in: rest, from: rest.startIndex)
        return unit.isEntity && !unit.decoded.isEmpty
            && unit.decoded.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains)
    }

    /// Reads one decoded HTML text unit (a character reference or a single Unicode scalar) at `start`.
    private static func nextHTMLUnit(
        in slice: Substring,
        from start: Substring.Index
    ) -> (decoded: String, next: Substring.Index, isEntity: Bool, isRawTagOrBreak: Bool) {
        let utf8 = slice.utf8
        func isASCIIAlpha(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }
        func isASCIIDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
        func isASCIIHex(_ b: UInt8) -> Bool { isASCIIDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66) }

        if utf8[start] == UInt8(ascii: "&") {
            let afterAmp = utf8.index(after: start)
            if afterAmp < utf8.endIndex {
                if utf8[afterAmp] == UInt8(ascii: "#") {
                    let afterHash = utf8.index(after: afterAmp)
                    if afterHash < utf8.endIndex {
                        let isHex = utf8[afterHash] == UInt8(ascii: "x") || utf8[afterHash] == UInt8(ascii: "X")
                        let digitsStart = isHex ? utf8.index(after: afterHash) : afterHash
                        var cursor = digitsStart
                        while cursor < utf8.endIndex, isHex ? isASCIIHex(utf8[cursor]) : isASCIIDigit(utf8[cursor]) {
                            cursor = utf8.index(after: cursor)
                        }
                        if cursor > digitsStart {
                            let end = (cursor < utf8.endIndex && utf8[cursor] == UInt8(ascii: ";")) ? utf8.index(after: cursor) : cursor
                            let decoded = String(slice[start ..< end]).decodingHTMLEntities(semicolonlessNumeric: true)
                            return (decoded, end, true, false)
                        }
                    }
                } else if isASCIIAlpha(utf8[afterAmp]) {
                    var cursor = utf8.index(after: afterAmp)
                    var length = 1
                    while cursor < utf8.endIndex, length < 32, isASCIIAlpha(utf8[cursor]) || isASCIIDigit(utf8[cursor]) {
                        cursor = utf8.index(after: cursor)
                        length += 1
                    }
                    if length >= 2, cursor < utf8.endIndex, utf8[cursor] == UInt8(ascii: ";") {
                        let name = String(decoding: utf8[afterAmp ..< cursor], as: UTF8.self)
                        if let decoded = HTML.namedEntities[name] {
                            return (decoded, utf8.index(after: cursor), true, false)
                        }
                    }
                    let nameBytes = Array(utf8[afterAmp ..< cursor])
                    if let legacyLength = HTML.legacyNamedEntityPrefixLength(in: nameBytes[...]) {
                        let name = String(decoding: nameBytes[0 ..< legacyLength], as: UTF8.self)
                        if let decoded = HTML.namedEntities[name] {
                            return (decoded, utf8.index(afterAmp, offsetBy: legacyLength), true, false)
                        }
                    }
                }
            }
        }

        let scalar = slice.unicodeScalars[start]
        let next = slice.unicodeScalars.index(after: start)
        let isRawTagOrBreak = scalar == "<" || scalar == ">" || scalar == "\n" || scalar == "\r"
        return (String(scalar), next, false, isRawTagOrBreak)
    }

    private static func stripLeadingHTMLWhitespace(_ slice: Substring) -> Substring {
        var cursor = slice.startIndex
        while cursor < slice.endIndex {
            let unit = nextHTMLUnit(in: slice, from: cursor)
            if !unit.decoded.isEmpty, unit.decoded.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) {
                cursor = unit.next
                continue
            }
            break
        }
        return slice[cursor...]
    }

    /// A pronunciation that starts `html`, bare (`/ɹʌn/ …`) or opening the first paragraph
    /// (`<p>/ɹʌn/</p>…` or `<p class="…">/ɹʌn/</p>…`), as text, and the HTML that's left without it.
    static func splitLeadingPronunciation(_ html: String) -> (pronunciation: String, rest: String)? {
        let paragraph = html.range(
            of: "^\\s*<p(?:\\s+(?:[^<>\"']|\"[^\"<]*\"|'[^'<]*')*+)?>",
            options: [.regularExpression, .caseInsensitive]
        )
        let start = paragraph?.upperBound ?? html.startIndex
        guard let range = leadingPronunciationRange(in: html[start...], isHTML: true) else { return nil }
        let pronunciation = String(html[range])
        var remainder = stripLeadingHTMLWhitespace(html[range.upperBound...])
        if let br = remainder.range(of: "^<br\\s*/?>", options: [.regularExpression, .caseInsensitive]) {
            remainder = stripLeadingHTMLWhitespace(remainder[br.upperBound...])
        }
        var rest = String(remainder)
        if let paragraph {
            // Drop the paragraph if the pronunciation was all it held — whether closed by `</p>`,
            // implicitly closed by a following block element, or left unclosed at EOF — otherwise
            // reopen it with its attributes around the remaining inline content.
            if let end = rest.range(of: "^</p\\s*>", options: [.regularExpression, .caseInsensitive]) {
                rest.removeSubrange(end)
            } else if !rest.isEmpty, !startsWithParagraphCloser(rest) {
                let openTag = String(html[paragraph]).trimmingCharacters(in: .whitespacesAndNewlines)
                rest = openTag + rest
            }
        }
        // Markup, so `&aelig;` is "æ": `pronunciationHTML` escapes it again.
        return (pronunciation.decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true), rest)
    }

    private static func startsWithParagraphCloser(_ html: String) -> Bool {
        guard let match = html.range(of: "^<([a-zA-Z][a-zA-Z0-9-]*)(?=[\\s/>])", options: .regularExpression) else {
            return false
        }
        let name = html[html.index(after: match.lowerBound) ..< match.upperBound].lowercased()
        return HTMLSanitizer.closesParagraph.contains(name)
    }

    // MARK: Passes

    private static func leadingPronunciation(_ html: String) -> String {
        guard let (pronunciation, rest) = splitLeadingPronunciation(html) else { return html }
        return "<div class=\"pron\">\(pronunciationHTML(pronunciation))</div>" + rest
    }

    /// `/ɹʌn/` → delimiters dimmed, so the sounds stand out.
    static func pronunciationHTML(_ pronunciation: String) -> String {
        let pairs: [Character: Character] = ["/": "/", "[": "]", "|": "|", "\\": "\\"]
        guard let first = pronunciation.first, let last = pronunciation.last, pronunciation.count > 2,
              pairs[first] == last
        else { return HTML.escape(pronunciation) }
        let inner = pronunciation.dropFirst().dropLast()
        return "<span class=\"delim\">\(HTML.escape(String(first)))</span>\(HTML.escape(String(inner)))<span class=\"delim\">\(HTML.escape(String(last)))</span>"
    }

    private static let sectionNames: Set<String> = [
        "usage note", "usage notes", "synonyms", "antonyms", "etymology", "origin",
        "derived terms", "related terms", "see also", "pronunciation", "translations",
        "anagrams", "descendants", "coordinate terms", "hypernyms", "hyponyms", "phrases", "idioms",
    ]

    private static func normalizeHeadingLabel(_ raw: String) -> String {
        raw.decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true)
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
            .lowercased()
    }

    /// `<p><b>Noun</b></p>` → a part-of-speech heading; `<p><b>Usage Note</b></p>` → a section label.
    private static func headings(_ html: String) -> String {
        html.replacingMatches(of: "<p>\\s*<b>([^<>]{1,40})</b>\\s*</p>", options: .caseInsensitive) { groups in
            let title = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = normalizeHeadingLabel(title)
            guard !normalized.isEmpty else { return groups[0] }
            let kind = sectionNames.contains(normalized) ? "section-label" : "pos"
            return "<h4 class=\"\(kind)\">\(title)</h4>"
        }
    }

    /// `<i>noun</i><br><ol>` (Wiktionary exports) → a part-of-speech heading.
    private static func inlinePartsOfSpeech(_ html: String) -> String {
        html.replacingMatches(of: "(?:<br\\s*/?>\\s*)?<i>([^<>]{1,30})</i>\\s*<br\\s*/?>\\s*(?=<ol(?:\\s|>|/))", options: .caseInsensitive) { groups in
            let title = groups[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.decodingHTMLEntities().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return groups[0] }
            return "<h4 class=\"pos\">\(title)</h4>"
        }
    }

    /// `<li>(<i>intransitive</i>) To go…` → the labels set apart, in italics, brackets upright.
    private static func senseLabels(_ html: String) -> String {
        html.replacingMatches(of: "<li>\\s*\\(((?:[^()<>]|</?i>){1,90})\\)\\s*", options: .caseInsensitive) { groups in
            guard let runs = italicTextRuns(groups[1]) else { return groups[0] }
            // Decode each run independently with HTML text rules before joining and escaping so
            // removing `<i>`/`</i>` cannot splice adjacent runs into a reference while valid
            // references (including `&alpha;` and legacy `&copy 2026`) keep their displayed text.
            let decoded = runs
                .map { $0.decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true) }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !decoded.isEmpty else { return groups[0] }
            return "<li><span class=\"labels\">(<i>\(HTML.escape(decoded))</i>)</span> "
        }
    }

    private static func italicTextRuns(_ text: String) -> [String]? {
        var depth = 0
        var runs: [String] = []
        var runStart = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let slice = text[index...]
            if slice.hasPrefix("<i>") || slice.hasPrefix("<I>") {
                if runStart < index { runs.append(String(text[runStart ..< index])) }
                depth += 1
                index = text.index(index, offsetBy: 3)
                runStart = index
            } else if slice.hasPrefix("</i>") || slice.hasPrefix("</I>") {
                if runStart < index { runs.append(String(text[runStart ..< index])) }
                depth -= 1
                if depth < 0 { return nil }
                index = text.index(index, offsetBy: 4)
                runStart = index
            } else {
                index = text.index(after: index)
            }
        }
        guard depth == 0 else { return nil }
        if runStart < text.endIndex { runs.append(String(text[runStart...])) }
        return runs
    }

    /// `<li>Synonyms: cheerful, glad</li>` → a labelled line whose words are lookups.
    private static func synonymLines(_ html: String) -> String {
        // Possessive, so a long run of spaces isn't retried against the list.
        html.replacingMatches(of: "<(?i:li)>\\s*+((?:Synonyms?|Antonyms?)):\\s*+([^<>]{1,600})</(?i:li)>") { groups in
            var seen = Set<String>()
            let words = groups[2]
                .split(separator: ",")
                .compactMap { raw -> String? in
                    let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !label.isEmpty else { return nil }
                    let decoded = label.decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !decoded.isEmpty else { return nil }
                    guard seen.insert(decoded.lowercased()).inserted else { return nil }
                    return "<a href=\"\(DefinitionRenderer.lookupLink(for: decoded))\">\(label)</a>"
                }
            guard !words.isEmpty else { return groups[0] }
            return "<li class=\"nyms\"><span class=\"nyms-label\">\(groups[1])</span> \(words.joined(separator: ", "))</li>"
        }
    }

    /// `[from 8th c.]` → a quiet note. Only in text: tags are matched as a whole (including quoted
    /// attributes containing `>`) and kept, so a note inside an attribute is left alone.
    private static func datingNotes(_ html: String) -> String {
        html.replacingMatches(of: "\(HTML.tagPattern)|\\[((?:from|since|first attested)\\b[^\\]<>]{0,40})\\]") { groups in
            groups[0].hasPrefix("<") ? groups[0] : "<span class=\"note\">[\(groups[1])]</span>"
        }
    }

    private static let etymologyOpenings = [
        "From ", "Borrowed from ", "Inherited from ", "Learned borrowing from ", "Semi-learned borrowing from ",
        "Coined by ", "Compound of ", "Blend of ", "Clipping of ", "Back-formation from ", "Calque of ",
        "Orthographic borrowing from ", "Unadapted borrowing from ", "Of uncertain origin", "Of unknown origin",
        "Uncertain.", "Unknown.", "Onomatopoeic",
    ]

    /// A paragraph that reads like an etymology → set apart under an "Origin" label, unless it
    /// already follows an "Origin" or "Etymology" heading (allowing whitespace and HTML comments
    /// between the heading and paragraph).
    private static func etymology(_ html: String) -> String {
        let gap = "(?:\\s|<!--(?:>|->|[^<>-]*+--!?>))*+"
        let existingHeading = "(<h([1-6])(?:\\s+[^<>]*+)?>([^<>]{0,80})</h\\2>\(gap))?"
        return html.replacingMatches(
            of: "\(existingHeading)<p>((?:(?!</?p\\b).){1,4000})</p>",
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) { groups in
            let text = HTML.stripTags(groups[4]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard etymologyOpenings.contains(where: { text.hasPrefix($0) }) else { return groups[0] }
            let label = normalizeHeadingLabel(groups[3])
            let hasOriginHeading = !groups[1].isEmpty && (label == "origin" || label == "etymology")
            let heading = hasOriginHeading ? groups[1] : "\(groups[1])<h4 class=\"section-label\">Origin</h4>"
            return "\(heading)<p class=\"etymology\">\(groups[4])</p>"
        }
    }

    // MARK: Helpers

    /// Replaces attribute values inside start tags, bodies of HTML comments, and raw-text element
    /// bodies (`<style>`, `<script>`, etc.) with short, collision-free tokens in one linear pass so
    /// structural patterns never match inside them and quotes inside raw text cannot mask later HTML.
    private static func maskTagAttributesAndComments(_ html: String) -> (html: String, marker: [UInt8], values: [String]) {
        let bytes = Array(html.utf8)
        guard bytes.contains(UInt8(ascii: "<")) else { return (html, [], []) }

        let commentOpen = Array("<!--".utf8)
        let cdataOpen = Array("<![CDATA[".utf8)
        let cdataClose = Array("]]>".utf8)
        let terminatorBytes = Array("\u{E001}".utf8)
        var markerBytes: [UInt8] = []

        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var values: [String] = []
        var namespaces = HTMLNamespaceStack()
        var index = 0

        func isASCIIAlpha(_ byte: UInt8) -> Bool {
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        }
        func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
        }
        func matches(_ pattern: [UInt8], at pos: Int, ignoringCase: Bool = false) -> Bool {
            guard pos + pattern.count <= bytes.count else { return false }
            for offset in 0 ..< pattern.count {
                var lhs = bytes[pos + offset]
                var rhs = pattern[offset]
                if ignoringCase {
                    if lhs >= 0x41 && lhs <= 0x5A { lhs += 32 }
                    if rhs >= 0x41 && rhs <= 0x5A { rhs += 32 }
                }
                if lhs != rhs { return false }
            }
            return true
        }
        func appendPlaceholder(for range: Range<Int>) {
            if markerBytes.isEmpty {
                markerBytes = HTML.uniqueMarker(prefix: "\u{E000}DK", absentFrom: bytes)
            }
            let id = values.count
            values.append(String(decoding: bytes[range], as: UTF8.self))
            output.append(contentsOf: markerBytes)
            output.append(contentsOf: String(id).utf8)
            output.append(contentsOf: terminatorBytes)
        }

        let dashes = Array("--".utf8)

        while index < bytes.count {
            if bytes[index] != UInt8(ascii: "<") {
                let start = index
                while index < bytes.count, bytes[index] != UInt8(ascii: "<") { index += 1 }
                if namespaces.isInsideForeignSubtree {
                    appendPlaceholder(for: start ..< index)
                } else {
                    output.append(contentsOf: bytes[start ..< index])
                }
                continue
            }
            if matches(commentOpen, at: index) {
                let bodyStart = index + 4
                var bodyEnd = bytes.count
                var closeEnd = bytes.count
                if bodyStart < bytes.count, bytes[bodyStart] == UInt8(ascii: ">") {
                    bodyEnd = bodyStart
                    closeEnd = bodyStart + 1
                } else if bodyStart + 1 < bytes.count, bytes[bodyStart] == UInt8(ascii: "-"), bytes[bodyStart + 1] == UInt8(ascii: ">") {
                    bodyEnd = bodyStart
                    closeEnd = bodyStart + 2
                } else {
                    var scan = bodyStart
                    while scan + 2 < bytes.count {
                        if matches(dashes, at: scan) {
                            if bytes[scan + 2] == UInt8(ascii: ">") {
                                bodyEnd = scan
                                closeEnd = scan + 3
                                break
                            }
                            if scan + 3 < bytes.count, bytes[scan + 2] == UInt8(ascii: "!"), bytes[scan + 3] == UInt8(ascii: ">") {
                                bodyEnd = scan
                                closeEnd = scan + 4
                                break
                            }
                        }
                        scan += 1
                    }
                }
                output.append(contentsOf: bytes[index ..< bodyStart])
                if bodyStart < bodyEnd { appendPlaceholder(for: bodyStart ..< bodyEnd) }
                output.append(contentsOf: bytes[bodyEnd ..< closeEnd])
                index = closeEnd
                continue
            }
            if namespaces.inForeignNode, matches(cdataOpen, at: index) {
                let bodyStart = index + cdataOpen.count
                var scan = bodyStart
                while scan + cdataClose.count <= bytes.count, !matches(cdataClose, at: scan) { scan += 1 }
                let bodyEnd = scan + cdataClose.count <= bytes.count ? scan : bytes.count
                let closeEnd = bodyEnd < bytes.count ? bodyEnd + cdataClose.count : bytes.count
                output.append(contentsOf: bytes[index ..< bodyStart])
                if bodyStart < bodyEnd { appendPlaceholder(for: bodyStart ..< bodyEnd) }
                output.append(contentsOf: bytes[bodyEnd ..< closeEnd])
                index = closeEnd
                continue
            }
            let isEndTag = index + 2 < bytes.count && bytes[index + 1] == UInt8(ascii: "/") && isASCIIAlpha(bytes[index + 2])
            // HTML5 treats `<!…`, `<?…`, and invalid end-tag openers (`</_…`, `</>`) as bogus
            // comments ending at the first `>`.
            if !isEndTag, index + 1 < bytes.count,
               bytes[index + 1] == UInt8(ascii: "!") || bytes[index + 1] == UInt8(ascii: "?") || bytes[index + 1] == UInt8(ascii: "/") {
                let bodyStart = index + 2
                var scan = bodyStart
                while scan < bytes.count, bytes[scan] != UInt8(ascii: ">") { scan += 1 }
                let closeEnd = scan < bytes.count ? scan + 1 : bytes.count
                output.append(contentsOf: bytes[index ..< bodyStart])
                if bodyStart < scan { appendPlaceholder(for: bodyStart ..< scan) }
                output.append(contentsOf: bytes[scan ..< closeEnd])
                index = closeEnd
                continue
            }
            let isStartTag = !isEndTag && index + 1 < bytes.count && isASCIIAlpha(bytes[index + 1])
            guard isStartTag || isEndTag else {
                output.append(bytes[index])
                index += 1
                continue
            }

            // Copy `<tagName` or `</tagName`.
            let tagStart = index
            let nameStart = index + (isEndTag ? 2 : 1)
            index = nameStart + 1
            while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "/"), bytes[index] != UInt8(ascii: ">") {
                index += 1
            }
            let tagName = String(decoding: bytes[nameStart ..< index], as: UTF8.self).lowercased()
            output.append(contentsOf: bytes[tagStart ..< index])

            // Scan attributes up to unquoted `>`, masking every attribute value (on both start
            // and end tags, matching HTML5's tokenizer so quoted `>` never ends a tag early).
            var closedTag = false
            var selfClosing = false
            var annotationEncoding: String?
            var hasFontBreakoutAttr = false
            let tracksEncoding = !isEndTag && tagName == "annotation-xml"
            let tracksFontBreakout = !isEndTag && tagName == "font"
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: ">") {
                    output.append(byte)
                    index += 1
                    closedTag = true
                    break
                }
                if isSpace(byte) {
                    selfClosing = false
                    output.append(byte)
                    index += 1
                    continue
                }
                if byte == UInt8(ascii: "/") {
                    selfClosing = true
                    output.append(byte)
                    index += 1
                    continue
                }
                selfClosing = false
                let attrStart = index
                while index < bytes.count, !isSpace(bytes[index]),
                      bytes[index] != UInt8(ascii: "="), bytes[index] != UInt8(ascii: "/"), bytes[index] != UInt8(ascii: ">") {
                    index += 1
                }
                if index == attrStart {
                    output.append(bytes[index])
                    index += 1
                    continue
                }
                let attrEnd = index
                let attrName = (tracksEncoding || tracksFontBreakout)
                    ? String(decoding: bytes[attrStart ..< attrEnd], as: UTF8.self).lowercased()
                    : ""
                let isEncodingAttr = tracksEncoding && annotationEncoding == nil && attrName == "encoding"
                if tracksFontBreakout, HTMLNamespaceStack.fontBreakoutAttributes.contains(attrName) {
                    hasFontBreakoutAttr = true
                }
                output.append(contentsOf: bytes[attrStart ..< attrEnd])
                let wsStart = index
                while index < bytes.count, isSpace(bytes[index]) { index += 1 }
                output.append(contentsOf: bytes[wsStart ..< index])
                guard index < bytes.count, bytes[index] == UInt8(ascii: "=") else {
                    if isEncodingAttr { annotationEncoding = "" }
                    continue
                }
                output.append(bytes[index])
                index += 1
                let postEqStart = index
                while index < bytes.count, isSpace(bytes[index]) { index += 1 }
                output.append(contentsOf: bytes[postEqStart ..< index])
                guard index < bytes.count else { break }
                let quote = bytes[index]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    output.append(quote)
                    index += 1
                    let valueStart = index
                    while index < bytes.count, bytes[index] != quote { index += 1 }
                    if isEncodingAttr {
                        annotationEncoding = String(decoding: bytes[valueStart ..< index], as: UTF8.self)
                            .decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true, attributeContext: true)
                    }
                    appendPlaceholder(for: valueStart ..< index)
                    if index < bytes.count {
                        output.append(quote)
                        index += 1
                    }
                } else {
                    let valueStart = index
                    while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">") { index += 1 }
                    if isEncodingAttr {
                        annotationEncoding = String(decoding: bytes[valueStart ..< index], as: UTF8.self)
                            .decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true, attributeContext: true)
                    }
                    if valueStart < index { appendPlaceholder(for: valueStart ..< index) }
                }
            }

            if closedTag, !namespaces.isAtForeignBreakoutBoundary,
               HTMLNamespaceStack.isForeignBreakout(
                   tagName: tagName,
                   isEnd: isEndTag,
                   hasFontBreakoutAttribute: hasFontBreakoutAttr
               ) {
                namespaces.breakOutOfForeignContent()
            }

            if isEndTag {
                if closedTag {
                    namespaces.pop(endTag: tagName)
                }
                continue
            }

            if closedTag {
                let usesHTMLRules = namespaces.usesHTMLRules(forChildTag: tagName)
                // Inside foreign content (or on `<svg/>`/`<math/>`), `/>` closes the element immediately.
                if (!usesHTMLRules || HTMLSanitizer.foreign.contains(tagName)), selfClosing {
                    continue
                }
                // Only HTML child-parsing mode opens raw-text parsing for `<style>`, `<script>`, etc.;
                // in SVG/MathML `<style>` stays in foreign content so CDATA inside it is honored.
                if usesHTMLRules, HTMLSanitizer.rawText.contains(tagName) {
                    let bodyStart = index
                    if tagName == "plaintext" {
                        if bodyStart < bytes.count { appendPlaceholder(for: bodyStart ..< bytes.count) }
                        index = bytes.count
                    } else {
                        let closing = Array("</\(tagName)".utf8)
                        var scan = bodyStart
                        var bodyEnd = bytes.count
                        while scan + closing.count <= bytes.count {
                            if bytes[scan] == UInt8(ascii: "<"), matches(closing, at: scan, ignoringCase: true) {
                                let after = scan + closing.count
                                if after >= bytes.count || isSpace(bytes[after]) || bytes[after] == UInt8(ascii: ">") || bytes[after] == UInt8(ascii: "/") {
                                    bodyEnd = scan
                                    break
                                }
                            }
                            scan += 1
                        }
                        if bodyStart < bodyEnd { appendPlaceholder(for: bodyStart ..< bodyEnd) }
                        // Resume at the closing tag so the ordinary attribute scanner handles its attributes.
                        index = bodyEnd
                    }
                    continue
                }
                namespaces.pushStartTag(tagName, encoding: annotationEncoding)
            }
        }
        guard !values.isEmpty else { return (html, [], []) }
        return (String(decoding: output, as: UTF8.self), markerBytes, values)
    }

    private static func unmask(_ html: String, marker markerBytes: [UInt8], values: [String]) -> String {
        guard !values.isEmpty, !markerBytes.isEmpty else { return html }
        let bytes = Array(html.utf8)
        let terminatorBytes = Array("\u{E001}".utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0

        while index < bytes.count {
            if bytes[index] == markerBytes[0], index + markerBytes.count <= bytes.count {
                var matched = true
                for offset in 1 ..< markerBytes.count where bytes[index + offset] != markerBytes[offset] {
                    matched = false
                    break
                }
                if matched {
                    var scan = index + markerBytes.count
                    var id = 0
                    var hasDigits = false
                    var overflowed = false
                    while scan < bytes.count, bytes[scan] >= 0x30, bytes[scan] <= 0x39 {
                        hasDigits = true
                        let (shifted, overflow1) = id.multipliedReportingOverflow(by: 10)
                        let (next, overflow2) = shifted.addingReportingOverflow(Int(bytes[scan] - 0x30))
                        if overflow1 || overflow2 {
                            overflowed = true
                            break
                        }
                        id = next
                        scan += 1
                    }
                    if hasDigits, !overflowed, id < values.count, scan + terminatorBytes.count <= bytes.count {
                        var termMatch = true
                        for offset in 0 ..< terminatorBytes.count where bytes[scan + offset] != terminatorBytes[offset] {
                            termMatch = false
                            break
                        }
                        if termMatch {
                            output.append(contentsOf: values[id].utf8)
                            index = scan + terminatorBytes.count
                            continue
                        }
                    }
                }
            }
            output.append(bytes[index])
            index += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func isPhonetic(_ text: String) -> Bool {
        let inner = text.dropFirst().dropLast()
        guard !inner.isEmpty, !inner.contains(" ") || inner.count < 40 else { return false }
        // Square brackets also hold usage labels like "[Archaic]", "[UK]", or "[Régional]";
        // require an actual IPA symbol rather than any non-ASCII accented letter.
        if text.first == "[", !containsIPASymbol(inner) { return false }
        // Reject things like "[1]" or "/usr/bin/": IPA has letters and at most a few digits.
        let letters = inner.filter(\.isLetter).count
        return letters * 2 >= inner.count && !inner.contains("/")
    }

    private static func containsIPASymbol(_ text: Substring) -> Bool {
        // Normalize to NFC so decomposed accented letters like "Re\u{0301}gional" precompose into
        // ordinary Latin-1 letters instead of looking like IPA combining diacritics.
        let scalars = String(text).precomposedStringWithCanonicalMapping.unicodeScalars
        var hasGreekIPA = false
        var hasOtherGreek = false
        for scalar in scalars {
            switch scalar.value {
            case 0x0250 ... 0x02AF, // IPA Extensions
                 0x02B0 ... 0x02B8, // IPA superscript modifiers (ʰ ʲ ʷ …)
                 0x02C8, 0x02CC, // primary / secondary stress (ˈ ˌ)
                 0x02D0, 0x02D1, // length marks (ː ˑ)
                 0x02DE, // rhotic hook (˞)
                 0x02E0 ... 0x02E9, // velar/lateral/pharyngeal modifiers & tone bars
                 0x1D00 ... 0x1DBF, // Phonetic Extensions & Supplement
                 0x00F0, 0x0127, 0x014B, // ð, ħ, ŋ
                 0x01C0 ... 0x01C3, // click letters (ǀ ǁ ǂ ǃ)
                 0x0318 ... 0x0326, 0x0329 ... 0x036F: // IPA combining marks (excluding cedilla/ogonek)
                return true
            case 0x03B2, 0x03B8, 0x03C7: // β, θ, χ (IPA only when not part of a Greek word)
                hasGreekIPA = true
            case 0x0370 ... 0x03FF:
                hasOtherGreek = true
            default:
                break
            }
        }
        return hasGreekIPA && !hasOtherGreek
    }
}
