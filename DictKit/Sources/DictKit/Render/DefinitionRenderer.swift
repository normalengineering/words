import Foundation

/// Converts every StarDict content type into one safe HTML dialect for the entry page.
///
/// Definitions are untrusted. The page also runs with JavaScript off, a Content-Security-Policy
/// that blocks the network, and link taps intercepted, so this sanitizing is defense in depth.
public enum DefinitionRenderer {
    /// Scheme for files in a dictionary's `res/` folder: `ndres://<dictionary-id>/<path>`.
    public static let resourceScheme = "ndres"
    /// StarDict's convention for links to other headwords: `bword://<word>`.
    public static let lookupScheme = "bword"

    /// The `bword://` link that looks `word` up when tapped, ready for an `href="…"`. `word` is
    /// text, not HTML: decode it first if it came from markup.
    static func lookupLink(for word: String) -> String {
        HTML.escape("\(lookupScheme)://" + (word.addingPercentEncoding(withAllowedCharacters: lookupAllowed) ?? word))
    }

    /// Path characters without "'", so wiki emphasis (`''…''`) can never match inside a link, and
    /// without ":", "@" and "/", so "a:80", "a@b" or "/term" can't read as a port, user or path.
    private static let lookupAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "':@/"))

    /// `hidesPronunciation` drops a leading pronunciation that's already shown under the headword.
    public static func html(for definition: Definition, dictionaryID: DictionaryID, hidesPronunciation: Bool = false) -> String {
        let html = parts(for: definition, dictionaryID: dictionaryID)
        guard hidesPronunciation, pronunciation(in: definition) != nil else { return html }
        // On UTF-16, not `Character`s: a combining mark after the `</div>` would join it to the next
        // character, and the match would run on to a later `</div>`.
        let source = html as NSString
        // Dot-all: a pronunciation can hold a line break.
        let range = source.range(of: "(?s)^(?:<div class=\"(?:html|text)\">)?<div class=\"pron\">.*?</div>", options: .regularExpression)
        guard range.location != NSNotFound else { return html }
        let removed = source.substring(with: range)
        let keptWrapper = removed.hasPrefix("<div class=\"html\">") ? "<div class=\"html\">" : removed.hasPrefix("<div class=\"text\">") ? "<div class=\"text\">" : ""
        return keptWrapper + source.substring(from: NSMaxRange(range)).drop { $0 == "\n" }
    }

    private static func parts(for definition: Definition, dictionaryID: DictionaryID) -> String {
        let base = dictionaryID.isFolderSafe ? "\(resourceScheme)://\(dictionaryID.rawValue)/" : nil
        var gridSlotsUsed = 0
        // Blank parts are skipped, as `pronunciation(in:)` skips them, so hiding it lines up.
        return definition.parts.filter { !$0.isBlank }.compactMap { part -> String? in
            switch part {
            case let .plainText(text):
                return plainTextHTML(text)
            case let .phonetic(text):
                return "<div class=\"pron\">\(HTML.escape(text))</div>"
            // Cleaning comes after typesetting, so nothing the typesetter does can undo it.
            case let .html(html):
                return "<div class=\"html\">\(HTMLSanitizer.clean(Typesetter.typeset(html), resourceBase: base, gridSlotsUsed: &gridSlotsUsed))</div>"
            case let .pango(markup):
                return "<div class=\"pango\">\(HTMLSanitizer.clean(Pango.toHTML(markup), resourceBase: base, gridSlotsUsed: &gridSlotsUsed))</div>"
            case let .xdxf(markup):
                return "<div class=\"xdxf\">\(HTMLSanitizer.clean(XDXF.toHTML(markup, resourceBase: base), resourceBase: base, gridSlotsUsed: &gridSlotsUsed))</div>"
            case let .wikiMarkup(text):
                return "<div class=\"wiki\">\(HTMLSanitizer.clean(WikiMarkup.toHTML(text), resourceBase: base, gridSlotsUsed: &gridSlotsUsed))</div>"
            case let .resources(paths):
                guard let base else { return nil }
                let rendered = paths.compactMap { resourceHTML(for: $0, base: base) }.joined()
                return rendered.isEmpty ? nil : rendered
            case let .image(data):
                guard let mimeType = imageMIMEType(data) else { return nil }
                return "<img src=\"data:\(mimeType);base64,\(data.base64EncodedString())\" alt=\"\">"
            case let .audio(data):
                return "<audio controls src=\"data:audio/wav;base64,\(data.base64EncodedString())\"></audio>"
            }
        }.joined(separator: "\n")
    }

    /// The pronunciation a definition starts with, to show under the headword. Found the same way
    /// the page sets it apart, and only at the start, so hiding it there removes this one.
    public static func pronunciation(in definition: Definition) -> String? {
        guard let first = definition.parts.first(where: { !$0.isBlank }) else { return nil }
        switch first {
        case let .phonetic(text):
            // The header isn't height-capped like the sections, so only a pronunciation's worth goes
            // there: 80 scalars, as for one found in the text (`Typesetter.leadingPronunciation`).
            // Not `Character`s, since one can hold thousands of marks that wrap line by line. A
            // longer part stays in its section.
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.unicodeScalars.count <= 80 ? text : nil
        case let .html(text):
            return Typesetter.splitLeadingPronunciation(text)?.pronunciation
        case let .plainText(text):
            return Typesetter.leadingPronunciation(in: text)
        default:
            return nil
        }
    }

    private static func plainTextHTML(_ text: String) -> String {
        if let pronunciation = Typesetter.leadingPronunciation(in: text),
           let range = text.range(of: pronunciation) {
            let rest = String(text[range.upperBound...])
            return "<div class=\"pron\">\(Typesetter.pronunciationHTML(pronunciation))</div>"
                + "<div class=\"text\">\(HTML.escapeMultiline(rest))</div>"
        }
        return "<div class=\"text\">\(HTML.escapeMultiline(text))</div>"
    }

    /// Plain text for sharing, copying and Siri snippets.
    public static func plainText(for definition: Definition) -> String {
        var gridSlotsUsed = 0
        return definition.parts.compactMap { part -> String? in
            switch part {
            case let .plainText(text), let .phonetic(text):
                text
            case let .wikiMarkup(text):
                HTML.stripTags(WikiMarkup.toHTML(text))
            // Converted as for the page, so blocks stay lines, then cleaned, so a `<style>` or
            // `<script>` doesn't end up as text.
            case let .html(markup):
                HTML.stripTags(HTMLSanitizer.clean(markup, gridSlotsUsed: &gridSlotsUsed))
            case let .pango(markup):
                HTML.stripTags(HTMLSanitizer.clean(Pango.toHTML(markup), gridSlotsUsed: &gridSlotsUsed), htmlNumericMapping: false)
            case let .xdxf(markup):
                HTML.stripTags(HTMLSanitizer.clean(XDXF.toHTML(markup), gridSlotsUsed: &gridSlotsUsed), htmlNumericMapping: false)
            case .resources, .image, .audio:
                nil
            }
        }
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    /// The definition on one line ("noun · A sweet fruit…"), for previews and Word of the Day.
    /// Leaves out a first line that only repeats `word`, and the pronunciation, which these
    /// places show on its own (`pronunciation(in:)`) or not at all.
    public static func summary(for definition: Definition, word: String) -> String {
        let parts = definition.parts.compactMap { part -> DefinitionPart? in
            switch part {
            case .phonetic: nil
            // XDXF starts with the headword and its transcription, which previews leave out too.
            case .xdxf(let markup):
                .xdxf(stripLeadingXDXFHeader(markup))
            default: part
            }
        }
        var lines: [(text: String, isXDXF: Bool)] = []
        var removedRepeatedHeadword = false
        var removedLeadingPronunciation = false
        for part in parts {
            let isXDXF: Bool
            let normalizedPart: DefinitionPart
            switch part {
            case .xdxf:
                isXDXF = true
                normalizedPart = part
            case let .html(markup):
                isXDXF = false
                let atEntryStart = !removedLeadingPronunciation && (
                    lines.isEmpty || (!removedRepeatedHeadword && lines.count == 1 && lines[0].text.lowercased() == word.lowercased())
                )
                if atEntryStart {
                    let stripped = stripLeadingHTMLHeader(markup, word: word, allowHeadword: lines.isEmpty && !removedRepeatedHeadword)
                    if stripped.removedHeadword { removedRepeatedHeadword = true }
                    if stripped.removedPronunciation { removedLeadingPronunciation = true }
                    normalizedPart = .html(stripped.html)
                } else {
                    normalizedPart = part
                }
            default:
                isXDXF = false
                normalizedPart = part
            }
            for line in plainText(for: Definition(parts: [normalizedPart])).split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { lines.append((trimmed, isXDXF)) }
            }
        }
        if !removedRepeatedHeadword, lines.first?.text.lowercased() == word.lowercased() {
            lines.removeFirst()
        }
        if !removedLeadingPronunciation,
           let first = lines.first, !first.isXDXF,
           let pronunciation = Typesetter.leadingPronunciation(in: first.text),
           let range = first.text.range(of: pronunciation) {
            let rest = first.text[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { lines.removeFirst() } else { lines[0].text = rest }
        }
        return lines.map(\.text).joined(separator: " · ")
    }

    /// Strips a leading HTML pronunciation before tags are flattened into plain text, including
    /// when a single HTML part begins with a repeated headword followed directly by a pronunciation
    /// (such as `<p>pear</p><p>/pɛə/<b>noun</b></p>`).
    private static func stripLeadingHTMLHeader(
        _ markup: String,
        word: String,
        allowHeadword: Bool
    ) -> (html: String, removedHeadword: Bool, removedPronunciation: Bool) {
        if let (_, rest) = Typesetter.splitLeadingPronunciation(markup) {
            return (rest, false, true)
        }
        guard allowHeadword else { return (markup, false, false) }
        let target = word.lowercased()
        // Leading block element repeating the headword (`<p>pear</p>…`, `<div>pear</div>…`, `<h3>pear</h3>…`),
        // scanned with quote- and comment-aware tag matching so quoted end-tag text cannot truncate it.
        if let (inner, afterHeadword) = splitLeadingHTMLBlock(markup) {
            let headwordText = plainText(for: Definition(parts: [.html(inner)]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !headwordText.contains(where: \.isNewline), headwordText.lowercased() == target,
               let (_, afterPron) = Typesetter.splitLeadingPronunciation(afterHeadword) {
                return (afterPron, true, true)
            }
        }
        // Leading bare headword line (`pear<br>/pɛə/<b>noun</b>` or `pear\n/pɛə/<b>noun</b>`).
        let linePattern = "^\\s*([^<>\\n\\r]{1,200}?)(?:<br\\s*/?>|[\\n\\r]+)"
        if let regex = try? NSRegularExpression(pattern: linePattern, options: .caseInsensitive),
           let match = regex.firstMatch(in: markup, range: NSRange(markup.startIndex..., in: markup)),
           let fullRange = Range(match.range(at: 0), in: markup),
           let textRange = Range(match.range(at: 1), in: markup) {
            let headwordText = String(markup[textRange])
                .decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if headwordText.lowercased() == target {
                let afterHeadword = String(markup[fullRange.upperBound...])
                if let (_, afterPron) = Typesetter.splitLeadingPronunciation(afterHeadword) {
                    return (afterPron, true, true)
                }
            }
        }
        return (markup, false, false)
    }

    private static let headwordBlockTags: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6"]

    /// Splits a leading `<p>`, `<div>`, or `<h1>`–`<h6>` block using quote- and comment-aware tag
    /// scanning so end-tag text inside quoted attributes or comments never truncates the block.
    private static func splitLeadingHTMLBlock(_ markup: String) -> (inner: String, rest: String)? {
        let bytes = Array(markup.utf8)
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D }
        func isTagChar(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
        }
        func matches(_ pattern: [UInt8], at pos: Int) -> Bool {
            guard pos + pattern.count <= bytes.count else { return false }
            for offset in 0 ..< pattern.count where bytes[pos + offset] != pattern[offset] { return false }
            return true
        }

        var index = 0
        while index < bytes.count, isSpace(bytes[index]) { index += 1 }
        guard index + 2 < bytes.count, bytes[index] == UInt8(ascii: "<") else { return nil }
        let nameStart = index + 1
        var nameEnd = nameStart
        while nameEnd < bytes.count, isTagChar(bytes[nameEnd]) { nameEnd += 1 }
        guard nameEnd > nameStart, nameEnd < bytes.count,
              isSpace(bytes[nameEnd]) || bytes[nameEnd] == UInt8(ascii: ">") || bytes[nameEnd] == UInt8(ascii: "/")
        else { return nil }
        let openTag = String(decoding: bytes[nameStart ..< nameEnd], as: UTF8.self).lowercased()
        guard headwordBlockTags.contains(openTag) else { return nil }
        let openResult = HTML.scanTagClose(in: bytes, from: nameEnd, isStartTag: true, stopAtLessThan: false)
        guard openResult.closed else { return nil }

        let bodyStart = openResult.end
        let maxBodyEnd = min(bytes.count, bodyStart + 2048)
        let commentOpen = Array("<!--".utf8)
        let dashes = Array("--".utf8)
        var scan = bodyStart
        var depth = 1

        while scan < maxBodyEnd {
            if bytes[scan] != UInt8(ascii: "<") {
                scan += 1
                continue
            }
            if matches(commentOpen, at: scan) {
                let cStart = scan + 4
                if cStart < bytes.count, bytes[cStart] == UInt8(ascii: ">") {
                    scan = cStart + 1
                    continue
                }
                if cStart + 1 < bytes.count, bytes[cStart] == UInt8(ascii: "-"), bytes[cStart + 1] == UInt8(ascii: ">") {
                    scan = cStart + 2
                    continue
                }
                var cScan = cStart
                var found = false
                while cScan + 2 < bytes.count {
                    if matches(dashes, at: cScan) {
                        if bytes[cScan + 2] == UInt8(ascii: ">") {
                            scan = cScan + 3
                            found = true
                            break
                        }
                        if cScan + 3 < bytes.count, bytes[cScan + 2] == UInt8(ascii: "!"), bytes[cScan + 3] == UInt8(ascii: ">") {
                            scan = cScan + 4
                            found = true
                            break
                        }
                    }
                    cScan += 1
                }
                if !found { return nil }
                continue
            }
            let tagStart = scan
            let isClosing = scan + 1 < bytes.count && bytes[scan + 1] == UInt8(ascii: "/")
            let tNameStart = scan + (isClosing ? 2 : 1)
            var tNameEnd = tNameStart
            while tNameEnd < bytes.count, isTagChar(bytes[tNameEnd]) { tNameEnd += 1 }
            guard tNameEnd > tNameStart else {
                scan += 1
                continue
            }
            let tagResult = HTML.scanTagClose(in: bytes, from: tNameEnd, isStartTag: true, stopAtLessThan: false)
            guard tagResult.closed else {
                scan += 1
                continue
            }
            if tNameEnd < bytes.count,
               isSpace(bytes[tNameEnd]) || bytes[tNameEnd] == UInt8(ascii: ">") || bytes[tNameEnd] == UInt8(ascii: "/") {
                let tagName = String(decoding: bytes[tNameStart ..< tNameEnd], as: UTF8.self).lowercased()
                let matchesOpenHeading = openTag.hasPrefix("h") && headwordBlockTags.contains(tagName) && tagName.hasPrefix("h")
                if isClosing, tagName == openTag || matchesOpenHeading {
                    depth -= 1
                    if depth == 0 {
                        let inner = String(decoding: bytes[bodyStart ..< tagStart], as: UTF8.self)
                        let rest = String(decoding: bytes[tagResult.end...], as: UTF8.self)
                        return (inner, rest)
                    }
                } else if !isClosing, openTag == "p", HTMLSanitizer.closesParagraph.contains(tagName) {
                    let inner = String(decoding: bytes[bodyStart ..< tagStart], as: UTF8.self)
                    let rest = String(decoding: bytes[tagStart...], as: UTF8.self)
                    return (inner, rest)
                } else if !isClosing, tagName == openTag {
                    depth += 1
                }
            }
            scan = tagResult.end
        }
        return nil
    }

    private static func stripLeadingXDXFHeader(_ markup: String) -> String {
        let cleaned = HTML.preprocessXML(markup)
        let attributes = "(?:\\s+(?:[^<>\"']|\"[^\"<]*\"|'[^'<]*')*+)?"
        let kBody = "(?:(?!</?k\\b)[\\s\\S])*?"
        let trBody = "(?:(?!</?tr\\b)[\\s\\S])*?"
        let leading = "^\\s*(?:<ar\(attributes)>\\s*)?(?:(?:<k\(attributes)>\(kBody)</k\\s*>|<tr\(attributes)>\(trBody)</tr\\s*>)\\s*)*"
        let withoutTopLevel = cleaned.replacingOccurrences(
            of: leading,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        // XDXF also permits a leading <tr> directly inside <def> before <deftext>.
        return withoutTopLevel.replacingOccurrences(
            of: "^(\\s*<def\(attributes)>\\s*)(?:<tr\(attributes)>\(trBody)</tr\\s*>\\s*)+",
            with: "$1",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    private static func resourceHTML(for line: String, base: String) -> String? {
        let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
        let (kind, rawPath) = parts.count == 2 ? (parts[0].lowercased(), parts[1]) : (HTML.resourceKind(forPath: line), line)
        return resourceHTML(kind: kind, path: rawPath, base: base)
    }

    static func resourceHTML(kind: String, path rawPath: String, base: String) -> String? {
        let path = String(rawPath.unicodeScalars.drop(while: { $0 == "/" }))
        guard !path.isEmpty,
              let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        // Escaped too: a name like "x&amp.png" would otherwise be read as "x&.png".
        let source = HTML.escape(base + encoded)
        switch kind {
        case "img": return "<img src=\"\(source)\" alt=\"\">"
        case "snd": return "<audio controls src=\"\(source)\"></audio>"
        default: return nil
        }
    }

    private static func imageMIMEType(_ data: Data) -> String? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        if data.starts(with: [0x42, 0x4D]) { return "image/bmp" }
        if data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) {
            return "image/tiff"
        }
        if data.starts(with: [0x00, 0x00, 0x01, 0x00]) { return "image/x-icon" }
        if data.count >= 12 {
            let i4 = data.index(data.startIndex, offsetBy: 4)
            let i8 = data.index(data.startIndex, offsetBy: 8)
            let i12 = data.index(data.startIndex, offsetBy: 12)
            if data.starts(with: [0x52, 0x49, 0x46, 0x46]), data[i8 ..< i12].elementsEqual([0x57, 0x45, 0x42, 0x50]) {
                return "image/webp"
            }
            if data[i4 ..< i8].elementsEqual("ftyp".utf8) {
                let brand = String(decoding: data[i8 ..< i12], as: UTF8.self)
                if brand == "avif" || brand == "avis" { return "image/avif" }
                let rawBoxSize = (UInt64(data[data.startIndex]) << 24)
                    | (UInt64(data[data.index(after: data.startIndex)]) << 16)
                    | (UInt64(data[data.index(data.startIndex, offsetBy: 2)]) << 8)
                    | UInt64(data[data.index(data.startIndex, offsetBy: 3)])
                let boxEnd = rawBoxSize == 0 ? data.count : Int(min(UInt64(data.count), rawBoxSize))
                if boxEnd >= 20 {
                    var offset = 16
                    while offset + 4 <= boxEnd {
                        let start = data.index(data.startIndex, offsetBy: offset)
                        let end = data.index(start, offsetBy: 4)
                        let compat = String(decoding: data[start ..< end], as: UTF8.self)
                        if compat == "avif" || compat == "avis" { return "image/avif" }
                        offset += 4
                    }
                }
                if ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(brand) { return "image/heic" }
            }
        }
        if isSVG(data) {
            return "image/svg+xml"
        }
        return nil
    }

    private static func isSVG(_ data: Data) -> Bool {
        // Reject non-XML blobs without allocating, then scan the XML prolog (BOM, `<?...?>`,
        // comments, `<!DOCTYPE ...>`) until the root element is known to be `<svg` (or `<prefix:svg`).
        func isASCIIWhitespace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }
        func decodeUTF16(bigEndian: Bool) -> String? {
            let body = data.dropFirst(2)
            var scan = body.startIndex
            while body.distance(from: scan, to: body.endIndex) >= 2 {
                let next = body.index(after: scan)
                let high = bigEndian ? body[scan] : body[next]
                let low = bigEndian ? body[next] : body[scan]
                if high == 0x00, isASCIIWhitespace(low) {
                    scan = body.index(after: next)
                    continue
                }
                guard high == 0x00, low == UInt8(ascii: "<") else { return nil }
                break
            }
            guard body.distance(from: scan, to: body.endIndex) >= 2 else { return nil }
            var units: [UInt16] = []
            units.reserveCapacity(body.distance(from: scan, to: body.endIndex) / 2)
            var i = scan
            while body.distance(from: i, to: body.endIndex) >= 2 {
                let next = body.index(after: i)
                let high = bigEndian ? body[i] : body[next]
                let low = bigEndian ? body[next] : body[i]
                units.append((UInt16(high) << 8) | UInt16(low))
                i = body.index(after: next)
            }
            return String(decoding: units, as: UTF16.self)
        }
        let sample: String
        if data.starts(with: [0xFE, 0xFF]) {
            guard let decoded = decodeUTF16(bigEndian: true) else { return false }
            sample = decoded
        } else if data.starts(with: [0xFF, 0xFE]) {
            guard let decoded = decodeUTF16(bigEndian: false) else { return false }
            sample = decoded
        } else {
            let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
            let trimmed = body.drop(while: isASCIIWhitespace)
            guard trimmed.first == UInt8(ascii: "<") else { return false }
            sample = String(decoding: trimmed, as: UTF8.self)
        }
        return hasSVGRoot(sample)
    }

    private static func hasSVGRoot(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        var index = 0
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }
        func matches(_ pattern: [UInt8], at pos: Int) -> Bool {
            guard pos + pattern.count <= bytes.count else { return false }
            for offset in 0 ..< pattern.count where bytes[pos + offset] != pattern[offset] { return false }
            return true
        }
        func find(_ pattern: [UInt8], from start: Int) -> Int? {
            guard !pattern.isEmpty, start + pattern.count <= bytes.count else { return nil }
            for pos in start ... (bytes.count - pattern.count) where matches(pattern, at: pos) { return pos }
            return nil
        }

        let piOpen = Array("<?".utf8)
        let piClose = Array("?>".utf8)
        let commentOpen = Array("<!--".utf8)
        let commentClose = Array("-->".utf8)
        let doctypeOpen = Array("<!DOCTYPE".utf8)

        while index < bytes.count {
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            guard index < bytes.count, bytes[index] == UInt8(ascii: "<") else { return false }
            if matches(piOpen, at: index) {
                guard let end = find(piClose, from: index + 2) else { return false }
                index = end + 2
                continue
            }
            if matches(commentOpen, at: index) {
                guard let end = find(commentClose, from: index + 4) else { return false }
                index = end + 3
                continue
            }
            if matches(doctypeOpen, at: index),
               index + doctypeOpen.count < bytes.count, isSpace(bytes[index + doctypeOpen.count]) {
                var scan = index + doctypeOpen.count
                var quote: UInt8 = 0
                var bracketDepth = 0
                var closed = false
                while scan < bytes.count {
                    let b = bytes[scan]
                    if quote != 0 {
                        if b == quote { quote = 0 }
                    } else if matches(commentOpen, at: scan) {
                        guard let end = find(commentClose, from: scan + 4) else { return false }
                        scan = end + 3
                        continue
                    } else if matches(piOpen, at: scan) {
                        guard let end = find(piClose, from: scan + 2) else { return false }
                        scan = end + 2
                        continue
                    } else if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") {
                        quote = b
                    } else if b == UInt8(ascii: "[") {
                        bracketDepth += 1
                    } else if b == UInt8(ascii: "]"), bracketDepth > 0 {
                        bracketDepth -= 1
                    } else if b == UInt8(ascii: ">"), bracketDepth == 0 {
                        scan += 1
                        closed = true
                        break
                    }
                    scan += 1
                }
                guard closed else { return false }
                index = scan
                continue
            }
            var nameEnd = index + 1
            while nameEnd < bytes.count, !isSpace(bytes[nameEnd]),
                  bytes[nameEnd] != UInt8(ascii: "/"), bytes[nameEnd] != UInt8(ascii: ">") {
                nameEnd += 1
            }
            guard nameEnd > index + 1, nameEnd < bytes.count else { return false }
            if bytes[nameEnd] == UInt8(ascii: "/") {
                guard nameEnd + 1 < bytes.count, bytes[nameEnd + 1] == UInt8(ascii: ">") else { return false }
            }
            let rootName = String(decoding: bytes[(index + 1) ..< nameEnd], as: UTF8.self)
            if let colon = rootName.firstIndex(of: ":") {
                guard colon > rootName.startIndex else { return false }
                return rootName[rootName.index(after: colon)...] == "svg"
            }
            return rootName == "svg"
        }
        return false
    }
}

private extension DefinitionPart {
    var isBlank: Bool {
        switch self {
        case let .plainText(text), let .html(text), let .phonetic(text), let .pango(text), let .xdxf(text), let .wikiMarkup(text):
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .resources(paths): paths.isEmpty
        case let .image(data), let .audio(data): data.isEmpty
        }
    }
}

enum HTML {
    /// By Unicode scalar, not `Character`: a `"` followed by a combining mark is one `Character`
    /// that wouldn't match `"`, and would end the attribute it's in.
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func escapeMultiline(_ text: String) -> String {
        escape(text.trimmingCharacters(in: .whitespacesAndNewlines))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    static func resourceKind(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "bmp": "img"
        case "wav", "mp3", "ogg", "oga", "m4a", "aac", "spx", "opus": "snd"
        default: "other"
        }
    }

    /// Matches a complete tag while respecting quoted attribute values, stopping at `<` inside
    /// unterminated quotes so scans stay linear.
    static let tagPattern = "<(?:[a-zA-Z!?]|/[a-zA-Z])(?:[^<>\"']|\"[^\"<]*\"|'[^'<]*')*+>"

    /// Newlines in text become `<br>`; ones inside tags (including quoted attributes containing
    /// `<` or `>`) stay untouched, in one linear pass.
    static func lineBreaksInText(_ html: String) -> String {
        let bytes = Array(html.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + 16)
        let br = Array("<br>".utf8)
        var index = 0

        func isASCIIAlpha(_ byte: UInt8) -> Bool {
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        }

        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\r") {
                if index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "\n") {
                    index += 1
                }
                output.append(contentsOf: br)
                index += 1
                continue
            }
            if byte == UInt8(ascii: "\n") {
                output.append(contentsOf: br)
                index += 1
                continue
            }
            if byte == UInt8(ascii: "<"), index + 1 < bytes.count {
                let next = bytes[index + 1]
                let isEndTag = next == UInt8(ascii: "/") && index + 2 < bytes.count && isASCIIAlpha(bytes[index + 2])
                let isStartTag = isASCIIAlpha(next)
                let isDecl = next == UInt8(ascii: "!") || next == UInt8(ascii: "?")
                if isStartTag || isEndTag || isDecl {
                    let start = index
                    var afterName = index + (isEndTag ? 2 : 1)
                    if isStartTag {
                        while afterName < bytes.count, !isASCIISpace(bytes[afterName]),
                              bytes[afterName] != UInt8(ascii: "/"), bytes[afterName] != UInt8(ascii: ">") {
                            afterName += 1
                        }
                    }
                    index = scanTagClose(in: bytes, from: afterName, isStartTag: isStartTag, stopAtLessThan: false).end
                    output.append(contentsOf: bytes[start ..< index])
                    continue
                }
            }
            output.append(byte)
            index += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func isASCIISpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }

    /// Scans from after a tag's name to its closing `>`, opening quoted attribute-value scanning
    /// only at the start of an attribute value (after `=` and optional ASCII whitespace), so quotes
    /// inside unquoted values like `title=can't` never swallow subsequent text or markup.
    static func scanTagClose(
        in bytes: [UInt8],
        from start: Int,
        isStartTag: Bool,
        stopAtLessThan: Bool
    ) -> (end: Int, closed: Bool) {
        var scan = start
        if !isStartTag {
            while scan < bytes.count {
                let current = bytes[scan]
                if stopAtLessThan, current == UInt8(ascii: "<") { return (scan, false) }
                if current == UInt8(ascii: ">") { return (scan + 1, true) }
                scan += 1
            }
            return (scan, false)
        }
        while scan < bytes.count {
            let current = bytes[scan]
            if stopAtLessThan, current == UInt8(ascii: "<") { return (scan, false) }
            if current == UInt8(ascii: ">") { return (scan + 1, true) }
            if isASCIISpace(current) || current == UInt8(ascii: "/") {
                scan += 1
                continue
            }
            while scan < bytes.count, !isASCIISpace(bytes[scan]),
                  bytes[scan] != UInt8(ascii: "="), bytes[scan] != UInt8(ascii: "/"), bytes[scan] != UInt8(ascii: ">") {
                if stopAtLessThan, bytes[scan] == UInt8(ascii: "<") { return (scan, false) }
                scan += 1
            }
            while scan < bytes.count, isASCIISpace(bytes[scan]) { scan += 1 }
            guard scan < bytes.count, bytes[scan] == UInt8(ascii: "=") else { continue }
            scan += 1
            while scan < bytes.count, isASCIISpace(bytes[scan]) { scan += 1 }
            guard scan < bytes.count else { break }
            let first = bytes[scan]
            if first == UInt8(ascii: "\"") || first == UInt8(ascii: "'") {
                scan += 1
                while scan < bytes.count, bytes[scan] != first {
                    if stopAtLessThan, bytes[scan] == UInt8(ascii: "<") { return (scan, false) }
                    scan += 1
                }
                if scan < bytes.count { scan += 1 }
            } else {
                while scan < bytes.count, !isASCIISpace(bytes[scan]), bytes[scan] != UInt8(ascii: ">") {
                    if stopAtLessThan, bytes[scan] == UInt8(ascii: "<") { return (scan, false) }
                    scan += 1
                }
            }
        }
        return (scan, false)
    }

    private static let blockBreakTags: Set<String> = [
        "p", "div", "pre", "li", "ol", "ul", "dl", "dt", "dd", "tr", "table", "blockquote",
        "h1", "h2", "h3", "h4", "h5", "h6", "address", "article", "aside", "center",
        "figcaption", "figure", "footer", "header", "section",
    ]

    /// Strips markup tags in one linear quote-aware pass, keeping block boundaries and table-cell
    /// spacing intact and decoding character references per text run.
    static func stripTags(_ html: String, htmlNumericMapping: Bool = true) -> String {
        let bytes = Array(html.utf8)
        var result = ""
        result.reserveCapacity(bytes.count)
        var textRun: [UInt8] = []
        var index = 0

        func isASCIIAlpha(_ byte: UInt8) -> Bool {
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        }
        func isNameChar(_ byte: UInt8) -> Bool {
            isASCIIAlpha(byte) || (byte >= 0x30 && byte <= 0x39) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
        }
        func flushTextRun() {
            guard !textRun.isEmpty else { return }
            result += String(decoding: textRun, as: UTF8.self)
                .decodingHTMLEntities(htmlNumericMapping: htmlNumericMapping, legacyNamedEntities: htmlNumericMapping)
            textRun.removeAll(keepingCapacity: true)
        }

        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<"), index + 1 < bytes.count {
                let next = bytes[index + 1]
                let isEndTag = next == UInt8(ascii: "/") && index + 2 < bytes.count && isASCIIAlpha(bytes[index + 2])
                let isStartTag = isASCIIAlpha(next)
                let isDecl = next == UInt8(ascii: "!") || next == UInt8(ascii: "?")
                if isStartTag || isEndTag || isDecl {
                    var scan = index + (isEndTag ? 2 : 1)
                    let nameStart = scan
                    if isStartTag || isEndTag {
                        while scan < bytes.count, isNameChar(bytes[scan]) { scan += 1 }
                    }
                    let name = (isStartTag || isEndTag)
                        ? String(decoding: bytes[nameStart ..< scan], as: UTF8.self).lowercased()
                        : ""
                    let (tagEnd, closed) = scanTagClose(in: bytes, from: scan, isStartTag: isStartTag, stopAtLessThan: true)
                    scan = tagEnd
                    if closed {
                        // Decode each text run before dropping the tag so removed markup cannot
                        // splice adjacent runs into a new HTML character reference.
                        flushTextRun()
                        if isStartTag, name == "br" || name == "hr" {
                            result.append("\n")
                        } else if isStartTag, name == "td" || name == "th" {
                            result.append(" ")
                        } else if (isStartTag || isEndTag), blockBreakTags.contains(name) {
                            result.append("\n")
                        }
                    } else {
                        textRun.append(contentsOf: bytes[index ..< scan])
                    }
                    index = scan
                    continue
                }
            }
            textRun.append(bytes[index])
            index += 1
        }
        flushTextRun()

        return result
            // Plain text has no use for non-breaking spaces.
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "(?<![ \t])[ \t]*\n\\s*", with: "\n", options: .regularExpression)
    }

    /// WHATWG HTML5 numeric character reference remappings for Windows-1252 `0x80`–`0x9F`.
    static let htmlLegacyNumericReferences: [UInt32: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026,
        0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160,
        0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019,
        0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
        0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153,
        0x9E: 0x017E, 0x9F: 0x0178,
    ]

    /// Strips XML comments (`<!-- ... -->`, including unclosed ones) and XML processing
    /// instructions (`<? ... ?>`), and replaces XML CDATA sections (`<![CDATA[ ... ]]>`) with
    /// HTML-escaped text in one linear pass.
    static func preprocessXML(_ markup: String) -> String {
        var hasSpecial = false
        var previousWasLessThan = false
        for byte in markup.utf8 {
            if previousWasLessThan, byte == UInt8(ascii: "!") || byte == UInt8(ascii: "?") {
                hasSpecial = true
                break
            }
            previousWasLessThan = byte == UInt8(ascii: "<")
        }
        guard hasSpecial else { return markup }

        let bytes = Array(markup.utf8)
        let commentOpen = Array("<!--".utf8)
        let commentClose = Array("-->".utf8)
        let cdataOpen = Array("<![CDATA[".utf8)
        let cdataClose = Array("]]>".utf8)
        let piClose = Array("?>".utf8)

        func matches(_ pattern: [UInt8], at pos: Int) -> Bool {
            guard pos + pattern.count <= bytes.count else { return false }
            for offset in 0 ..< pattern.count where bytes[pos + offset] != pattern[offset] { return false }
            return true
        }

        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0

        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<"), index + 1 < bytes.count {
                let next = bytes[index + 1]
                if next == UInt8(ascii: "?") {
                    var scan = index + 2
                    while scan + piClose.count <= bytes.count, !matches(piClose, at: scan) {
                        scan += 1
                    }
                    index = scan + piClose.count <= bytes.count ? scan + piClose.count : bytes.count
                    continue
                }
                if next == UInt8(ascii: "!") {
                    if matches(commentOpen, at: index) {
                        var scan = index + commentOpen.count
                        while scan + commentClose.count <= bytes.count, !matches(commentClose, at: scan) {
                            scan += 1
                        }
                        index = scan + commentClose.count <= bytes.count ? scan + commentClose.count : bytes.count
                        continue
                    }
                    if matches(cdataOpen, at: index) {
                        let bodyStart = index + cdataOpen.count
                        var scan = bodyStart
                        while scan + cdataClose.count <= bytes.count, !matches(cdataClose, at: scan) {
                            scan += 1
                        }
                        let bodyEnd = scan + cdataClose.count <= bytes.count ? scan : bytes.count
                        let text = String(decoding: bytes[bodyStart ..< bodyEnd], as: UTF8.self)
                        output.append(contentsOf: escape(text).utf8)
                        index = bodyEnd < bytes.count ? bodyEnd + cdataClose.count : bytes.count
                        continue
                    }
                }
            }
            output.append(bytes[index])
            index += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    static func uniqueMarker(prefix: String, absentFrom bytes: [UInt8]) -> [UInt8] {
        let prefixBytes = Array(prefix.utf8)
        while true {
            let digits = String(UInt64.random(in: 0 ... .max), radix: 16)
            let nonce = String(repeating: "0", count: 16 - digits.count) + digits
            let candidate = prefixBytes + Array("\(nonce)_".utf8)
            if !containsBytes(candidate, in: bytes) { return candidate }
        }
    }

    static func containsBytes(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        let first = needle[0]
        let limit = haystack.count - needle.count
        var index = 0
        while index <= limit {
            if haystack[index] == first {
                var matched = true
                for offset in 1 ..< needle.count where haystack[index + offset] != needle[offset] {
                    matched = false
                    break
                }
                if matched { return true }
            }
            index += 1
        }
        return false
    }

    /// Replaces each `<tag attributes>` / `</tag>` using `transform`, leaving text untouched.
    /// Tag patterns here stop at the next `<`, so a run of unclosed tags stays linear.
    static func mapTags(_ markup: String, _ transform: (_ name: String, _ isClosing: Bool, _ attributes: String) -> String?) -> String {
        // Possessive, so a long unclosed name isn't split between the groups again and again.
        // A ">" inside a quoted value belongs to the value. Quoted values stop at "<", which keeps
        // unterminated quotes linear.
        markup.replacingMatches(of: "<(/?)([a-zA-Z_][a-zA-Z0-9_-]*+)((?:[^<>\"']|\"[^\"<]*\"|'[^'<]*')*+)>") { groups in
            transform(groups[2].lowercased(), !groups[1].isEmpty, groups[3]) ?? groups[0]
        }
    }

    /// The value of the attribute called `name` in a tag's attribute text.
    static func attribute(_ name: String, in attributes: String) -> String? {
        self.attributes(in: attributes)[name.lowercased()]
    }

    /// A tag's attributes that have values, by lowercased name, read the way a browser reads them:
    /// text inside another attribute's quoted value never counts, and the first of a name wins.
    static func attributes(in text: String) -> [String: String] {
        let bytes = Array(text.utf8)
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C }
        func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        var values: [String: String] = [:]
        var index = 0
        while index < bytes.count {
            while index < bytes.count, isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") { index += 1 }
            let nameStart = index
            while index < bytes.count, !isSpace(bytes[index]),
                  bytes[index] != UInt8(ascii: "="), bytes[index] != UInt8(ascii: "/"), bytes[index] != UInt8(ascii: ">") {
                index += 1
            }
            guard index > nameStart else {
                index += 1
                continue
            }
            let name = string(nameStart ..< index).lowercased()
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            guard index < bytes.count, bytes[index] == UInt8(ascii: "=") else { continue }
            index += 1
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            let value: String
            if index < bytes.count, bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'") {
                let quote = bytes[index]
                let valueStart = index + 1
                index = valueStart
                while index < bytes.count, bytes[index] != quote { index += 1 }
                value = string(valueStart ..< index)
                index += 1
            } else {
                let valueStart = index
                while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: ">") { index += 1 }
                value = string(valueStart ..< index)
            }
            if values[name] == nil { values[name] = value }
        }
        return values
    }
}

extension String {
    /// Decodes numeric (`&#8212;`, `&#x27;`) and WHATWG HTML5 named (`&mdash;`, `&alpha;`) character references.
    /// When `htmlNumericMapping` is `true`, numeric references in `0x80`–`0x9F` follow HTML5's
    /// Windows-1252 remapping; pass `false` for XML inputs that decode numeric scalars literally.
    /// When `legacyNamedEntities` is `true`, also decodes WHATWG HTML5 legacy named-reference prefixes
    /// without a trailing semicolon (`&copy 2026`, `&notanentity;`). When `attributeContext` is also
    /// `true`, semicolonless legacy named references followed by `=` or an ASCII alphanumeric stay
    /// literal per HTML5 attribute-value parsing (`?a=1&copy=2` stays `?a=1&copy=2`, while `?q=a&amp-b`
    /// decodes to `?q=a&-b`). When `semicolonlessNumeric` is `true`, also decodes semicolonless
    /// numeric references (`&#169 2026`).
    func decodingHTMLEntities(
        htmlNumericMapping: Bool = true,
        legacyNamedEntities: Bool = false,
        semicolonlessNumeric: Bool = false,
        attributeContext: Bool = false
    ) -> String {
        guard contains("&") else { return self }
        let bytes = Array(utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0

        func isASCIIAlpha(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        }
        func isASCIIDigit(_ b: UInt8) -> Bool {
            b >= 0x30 && b <= 0x39
        }
        func isASCIIHex(_ b: UInt8) -> Bool {
            isASCIIDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
        }
        func decodeNumeric(digitsStart: Int, digitsEnd: Int, isHex: Bool) -> String? {
            var nonZeroStart = digitsStart
            while nonZeroStart < digitsEnd, bytes[nonZeroStart] == UInt8(ascii: "0") { nonZeroStart += 1 }
            if nonZeroStart == digitsEnd {
                // HTML5 maps U+0000 character references to U+FFFD rather than injecting NUL.
                return "\u{FFFD}"
            }
            if digitsEnd - nonZeroStart <= (isHex ? 6 : 7),
               let rawCode = UInt32(String(decoding: bytes[nonZeroStart ..< digitsEnd], as: UTF8.self), radix: isHex ? 16 : 10) {
                let code = htmlNumericMapping ? (HTML.htmlLegacyNumericReferences[rawCode] ?? rawCode) : rawCode
                if let scalar = Unicode.Scalar(code) {
                    return String(scalar)
                }
            }
            return htmlNumericMapping ? "\u{FFFD}" : nil
        }

        while index < bytes.count {
            if bytes[index] != UInt8(ascii: "&") {
                let start = index
                while index < bytes.count, bytes[index] != UInt8(ascii: "&") { index += 1 }
                output.append(contentsOf: bytes[start ..< index])
                continue
            }
            let afterAmp = index + 1
            if afterAmp < bytes.count, bytes[afterAmp] == UInt8(ascii: "#") {
                let isHex = afterAmp + 1 < bytes.count && (bytes[afterAmp + 1] == UInt8(ascii: "x") || bytes[afterAmp + 1] == UInt8(ascii: "X"))
                let digitsStart = afterAmp + (isHex ? 2 : 1)
                var digitsEnd = digitsStart
                while digitsEnd < bytes.count, isHex ? isASCIIHex(bytes[digitsEnd]) : isASCIIDigit(bytes[digitsEnd]) {
                    digitsEnd += 1
                }
                if digitsEnd > digitsStart {
                    let hasSemicolon = digitsEnd < bytes.count && bytes[digitsEnd] == UInt8(ascii: ";")
                    if (hasSemicolon || semicolonlessNumeric),
                       let decoded = decodeNumeric(digitsStart: digitsStart, digitsEnd: digitsEnd, isHex: isHex) {
                        output.append(contentsOf: decoded.utf8)
                        index = hasSemicolon ? digitsEnd + 1 : digitsEnd
                        continue
                    }
                }
            } else if afterAmp < bytes.count, isASCIIAlpha(bytes[afterAmp]) {
                let maxEnd = min(bytes.count, afterAmp + 32)
                var nameEnd = afterAmp + 1
                while nameEnd < maxEnd, isASCIIAlpha(bytes[nameEnd]) || isASCIIDigit(bytes[nameEnd]) {
                    nameEnd += 1
                }
                if nameEnd - afterAmp >= 2, nameEnd < bytes.count, bytes[nameEnd] == UInt8(ascii: ";") {
                    let name = String(decoding: bytes[afterAmp ..< nameEnd], as: UTF8.self)
                    if let decoded = HTML.namedEntities[name] {
                        output.append(contentsOf: decoded.utf8)
                        index = nameEnd + 1
                        continue
                    }
                }
                if legacyNamedEntities,
                   let legacyLength = HTML.legacyNamedEntityPrefixLength(in: bytes[afterAmp ..< nameEnd]) {
                    let end = afterAmp + legacyLength
                    let blockedInAttribute = attributeContext && end < bytes.count && (
                        bytes[end] == UInt8(ascii: "=") || isASCIIAlpha(bytes[end]) || isASCIIDigit(bytes[end])
                    )
                    if !blockedInAttribute {
                        let name = String(decoding: bytes[afterAmp ..< end], as: UTF8.self)
                        if let decoded = HTML.namedEntities[name] {
                            output.append(contentsOf: decoded.utf8)
                            index = end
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

    /// Replaces every match of `pattern` with what `transform` returns for it. `groups[0]` is the
    /// whole match and the rest are its capture groups, empty where a group took no part.
    func replacingMatches(
        of pattern: String,
        options: NSRegularExpression.Options = [],
        with transform: (_ groups: [String]) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        let source = self as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: self, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            cursor = match.range.location + match.range.length
            let groups = (0 ..< match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : source.substring(with: range)
            }
            result += transform(groups)
        }
        result += source.substring(from: cursor)
        return result
    }
}
