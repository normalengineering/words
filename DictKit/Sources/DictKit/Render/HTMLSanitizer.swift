import Foundation

/// Makes a dictionary's markup safe and self-contained for the entry page, in one linear pass.
///
/// Rather than patching markup with patterns, it reads it tag by tag the way a browser does and
/// writes it out again: allowed elements with allowed attributes, re-quoted, and every other `<`
/// as text, so no `<` in the result starts anything it didn't build. Removed elements go with
/// their contents; other tags it doesn't allow go but keep their text. Elements are closed where a
/// browser would close them and stray end tags are dropped, so a definition can't close, restyle
/// or hide the page around it.
///
/// Definitions are untrusted. The page also runs with JavaScript off and a Content-Security-Policy
/// that blocks the network; this is what keeps the markup from reaching either.
enum HTMLSanitizer {
    /// With `resourceBase`, relative `src`s point into the dictionary's resources and relative
    /// `href`s become lookups, as StarDict dictionaries mean them.
    static func clean(_ html: String, resourceBase: String? = nil) -> String {
        var gridSlotsUsed = 0
        return clean(html, resourceBase: resourceBase, gridSlotsUsed: &gridSlotsUsed)
    }

    /// Cleans `html` while sharing `gridSlotsUsed` across multiple parts of one definition.
    static func clean(_ html: String, resourceBase: String? = nil, gridSlotsUsed: inout Int) -> String {
        var cleaner = Cleaner(bytes: Array(html.utf8), resourceBase: resourceBase, totalGridSlots: gridSlotsUsed)
        let result = cleaner.run()
        gridSlotsUsed = cleaner.totalGridSlots
        return result
    }

    /// Dropped with everything inside them. Raw-text ones end at their first end tag; the others can
    /// nest, so their nesting is counted.
    static let rawText: Set = ["iframe", "noembed", "noframes", "plaintext", "script", "style", "textarea", "title", "xmp"]
    /// Foreign content, where "/>" closes an element.
    static let foreign: Set = ["math", "svg"]
    static let removedWithContents: Set = [
        "applet", "iframe", "math", "noembed", "noframes", "noscript", "object", "plaintext", "script",
        "select", "style", "svg", "template", "textarea", "title", "xmp", "frameset",
    ]

    private static let globalAttributes: Set = ["class", "dir", "lang", "style", "title"]

    /// Allowed elements and the attributes each may keep, besides `globalAttributes`.
    private static let allowed: [String: Set<String>] = [
        "a": ["href"], "abbr": [], "acronym": [], "address": [], "article": [], "aside": [],
        "audio": ["controls", "src"], "b": [], "bdi": [], "bdo": [], "big": [], "blockquote": [], "br": [],
        "caption": [], "center": [], "cite": [], "code": [], "col": ["span"], "colgroup": ["span"], "dd": [],
        "del": [], "dfn": [], "div": ["align"], "dl": [], "dt": [], "em": [], "figcaption": [], "figure": [],
        "font": ["color", "face", "size"], "footer": [], "h1": [], "h2": [], "h3": [], "h4": [], "h5": [], "h6": [],
        "header": [], "hr": [], "i": [], "img": ["alt", "height", "src", "width"], "ins": [], "kbd": [],
        "li": ["value"], "mark": [], "nobr": [], "ol": ["reversed", "start", "type"], "p": ["align"], "pre": [],
        "q": [], "rb": [], "rp": [], "rt": [], "ruby": [], "s": [], "samp": [], "section": [], "small": [],
        "source": ["src", "type"], "span": [], "strike": [], "strong": [], "sub": [], "sup": [],
        "table": ["border", "cellpadding", "cellspacing", "width"], "tbody": [],
        "td": ["align", "colspan", "rowspan", "valign", "width"], "tfoot": [],
        "th": ["align", "colspan", "rowspan", "scope", "valign", "width"], "thead": [], "time": [], "tr": [],
        "tt": [], "u": [], "ul": ["type"], "var": [], "wbr": [],
    ]

    private static let voidElements: Set = ["br", "col", "hr", "img", "source", "wbr"]
    /// Attributes that are meaningless without a value (unlike boolean attributes such as `controls` or `reversed`).
    private static let valuedOnlyAttributes: Set = ["href", "src", "style", "colspan", "rowspan", "span"]
    /// Deeper elements are left out, keeping their text, as browsers cap nesting too. It keeps
    /// every search of the open elements short.
    private static let maxDepth = 128

    /// Starting one of these ends an open `<p>`.
    static let closesParagraph: Set = [
        "address", "article", "aside", "blockquote", "center", "dd", "div", "dl", "dt", "figcaption", "figure",
        "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "ol", "p", "pre", "section", "table", "ul",
    ]
    /// Where a browser stops looking for an open `<p>` to end.
    private static let paragraphScope: Set = ["caption", "table", "td", "th"]
    /// Where a browser stops looking for an open `<li>`, `<dd>` or `<dt>` to end: block elements
    /// other than `address`, `div` and `p`.
    private static let listItemScope: Set = [
        "article", "aside", "blockquote", "caption", "center", "dl", "figcaption", "figure", "footer", "h1", "h2",
        "h3", "h4", "h5", "h6", "header", "ol", "pre", "section", "table", "tbody", "td", "tfoot", "th", "thead",
        "tr", "ul",
    ]

    private static let tableParts: Set = ["caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr"]
    /// Open elements that hold only table parts: a browser moves anything else out of the table.
    private static let tableStructure: Set = ["colgroup", "table", "tbody", "tfoot", "thead", "tr"]
    private static let headings: Set = ["h1", "h2", "h3", "h4", "h5", "h6"]
    /// What a browser ends implicitly, as before `<rt>`.
    private static let impliedEnds: Set = ["dd", "dt", "li", "p", "rb", "rp", "rt"]

    /// Inline style a dictionary may keep: how text looks and sits, not layout. Nested `position`,
    /// `display`, columns or grid can take a browser seconds to lay out, blanking the whole page.
    private static let styleProperties: Set = [
        "background-color", "color", "direction", "font", "font-family", "font-size", "font-style",
        "font-variant", "font-weight", "letter-spacing", "line-height", "margin", "margin-bottom",
        "margin-left", "margin-right", "margin-top", "padding", "padding-bottom", "padding-left",
        "padding-right", "padding-top", "text-align", "text-decoration", "text-decoration-color",
        "text-decoration-line", "text-decoration-style", "text-indent", "text-transform", "unicode-bidi",
        "vertical-align", "white-space", "word-spacing",
    ]

    /// Table grid slots a definition may use (see `Cleaner.gridRows`). WebKit spends about 31
    /// bytes on each, so this is under 2 MB; real tables use a few hundred.
    static let maxGridSlots = 50_000
    private static let spanAttributes: Set = ["colspan", "rowspan", "span"]

    private static let linkSchemes: Set = ["bword", "http", "https", "mailto", DefinitionRenderer.resourceScheme]
    private static let sourceSchemes: Set = ["data", DefinitionRenderer.resourceScheme]

    private struct Cleaner {
        let bytes: [UInt8]
        let resourceBase: String?
        var output: [UInt8] = []
        var open: [String] = []
        /// How many of each element are open, so most searches of `open` can be skipped.
        var openCount: [String: Int] = [:]
        /// Elements left out past the depth cap whose end tags haven't come yet, in order: those
        /// end tags end nothing that was written. Counted by name too, so an end tag for a name
        /// that isn't there doesn't search them all.
        var dropped: [String] = []
        var droppedCount: [String: Int] = [:]
        private struct TableGrid {
            var completedGroupRows = 0
            var currentGroupRows = 0
            var currentGroupSpanRows = 0
            var maxRowWidth = 0
            var definedColumns = 0
            /// Provisional column count added by the open `<colgroup>`, replaced when its first
            /// child `<col>` is emitted (per HTML5 table model).
            var pendingColgroupSpan = 0
            var currentRowColumns = 0
            /// Whether cells written directly inside a table or row-group are accumulating in one
            /// browser-synthesized implicit `<tr>`.
            var inImplicitRow = false
            /// Occupied columns carried by active `rowspan`s into subsequent rows of the current
            /// row group: index 0 is `currentGroupRows + 1`, index 1 is `currentGroupRows + 2`, etc.
            var carriedColumns: [Int] = []
            var slots = 0

            var rows: Int { completedGroupRows + max(currentGroupRows, currentGroupSpanRows) }

            mutating func advanceRow() {
                currentGroupRows += 1
                currentGroupSpanRows = max(currentGroupSpanRows, currentGroupRows)
                currentRowColumns = carriedColumns.isEmpty ? 0 : carriedColumns.removeFirst()
            }

            /// Ends the current row group (`<tbody>`/`<thead>`/`<tfoot>` boundary), clearing
            /// carried row spans while retaining rows allocated by `rowspan` in
            /// `completedGroupRows` (WebKit's `RenderTableSection::addCell` allocates them).
            mutating func endRowGroup() {
                inImplicitRow = false
                carriedColumns.removeAll()
                guard currentGroupRows > 0 || currentGroupSpanRows > 0 else { return }
                completedGroupRows += max(currentGroupRows, currentGroupSpanRows)
                currentGroupRows = 0
                currentGroupSpanRows = 0
            }
        }

        /// Sum of per-table grid slot estimates across the definition (including nested tables).
        /// WebKit gives each row a slot for every column of its table, so one wide row and many
        /// short ones make rows × columns slots, quadratic in the markup.
        var totalGridSlots: Int
        private var openTables: [TableGrid] = []
        var position = 0

        init(bytes: [UInt8], resourceBase: String?, totalGridSlots: Int = 0) {
            self.bytes = bytes
            self.resourceBase = resourceBase
            self.totalGridSlots = totalGridSlots
            output.reserveCapacity(bytes.count + 64)
        }

        mutating func run() -> String {
            var markupRemovedSinceText = false
            var lastTextStart = 0
            while position < bytes.count {
                if bytes[position] == UInt8(ascii: "<") {
                    let countBefore = output.count
                    readMarkup()
                    markupRemovedSinceText = (output.count == countBefore)
                } else {
                    if markupRemovedSinceText {
                        escapeTrailingReferencePrefix(from: lastTextStart)
                        markupRemovedSinceText = false
                    }
                    lastTextStart = output.count
                    // Copy text up to the next "<" in one go.
                    let start = position
                    while position < bytes.count, bytes[position] != UInt8(ascii: "<") { position += 1 }
                    output.append(contentsOf: bytes[start ..< position])
                }
            }
            if !open.isEmpty { closeDown(to: 0) }
            return String(decoding: output, as: UTF8.self)
        }

        /// Preserves character-reference boundaries when markup between two text runs is removed:
        /// - If the previous run ended with an HTML5 semicolonless numeric (`&#169`, `&#xA9`) or
        ///   legacy named (`&copy`, `&not`) reference, inserts `;` after the recognized reference
        ///   so the browser preserves its original decoded character without splicing subsequent text.
        /// - Otherwise, if the run ended with an incomplete reference prefix (`&`, `&#`, `&#x`,
        ///   `&am`, `&alpha`), escapes `&` to `&amp;` so adjacent runs cannot form a new reference.
        private mutating func escapeTrailingReferencePrefix(from start: Int) {
            guard start < output.count else { return }
            var scan = output.count
            while scan > start {
                let byte = output[scan - 1]
                if byte == UInt8(ascii: "&") {
                    let tailStart = scan
                    let tail = output[tailStart ..< output.count]
                    if tail.first == UInt8(ascii: "#") {
                        let isHex = tail.count >= 2 && (output[tailStart + 1] == UInt8(ascii: "x") || output[tailStart + 1] == UInt8(ascii: "X"))
                        let digitsStart = tailStart + (isHex ? 2 : 1)
                        var digitsEnd = digitsStart
                        while digitsEnd < output.count {
                            let b = output[digitsEnd]
                            let valid = (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
                                || (isHex && ((b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f")) || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "F"))))
                            if !valid { break }
                            digitsEnd += 1
                        }
                        if digitsEnd > digitsStart {
                            output.insert(UInt8(ascii: ";"), at: digitsEnd)
                            return
                        }
                    } else if let legacyLength = HTML.legacyNamedEntityPrefixLength(in: tail) {
                        output.insert(UInt8(ascii: ";"), at: tailStart + legacyLength)
                        return
                    }
                    output.insert(
                        contentsOf: [UInt8(ascii: "a"), UInt8(ascii: "m"), UInt8(ascii: "p"), UInt8(ascii: ";")],
                        at: tailStart
                    )
                    return
                }
                if isLetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) {
                    scan -= 1
                    continue
                }
                if byte == UInt8(ascii: "#"), scan - 2 >= start, output[scan - 2] == UInt8(ascii: "&") {
                    scan -= 1
                    continue
                }
                return
            }
        }

        // MARK: Reading

        /// At a "<": a comment, a declaration, a tag, or just text.
        private mutating func readMarkup() {
            if matches("<!--", at: position) {
                position = commentEnd(from: position + 4)
                return
            }
            let next = position + 1 < bytes.count ? bytes[position + 1] : 0
            if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                // <!DOCTYPE …>, <![CDATA[ … ]]>, <?xml …?>: end at the first ">", as browsers do.
                position = find(">", from: position + 2).map { $0 + 1 } ?? bytes.count
                return
            }
            let isEnd = next == UInt8(ascii: "/")
            let nameStart = position + (isEnd ? 2 : 1)
            guard nameStart < bytes.count, isLetter(bytes[nameStart]) else {
                if isEnd, nameStart < bytes.count {
                    // HTML5 treats `</>` and invalid end-tag openers (`</_…`) as bogus comments through `>`.
                    position = find(">", from: nameStart).map { $0 + 1 } ?? bytes.count
                    return
                }
                write("&lt;")
                position += 1
                return
            }
            guard let tag = readTag(nameStart: nameStart) else {
                // Cut off by the end of the definition: browsers drop it, and the rest with it.
                position = bytes.count
                return
            }
            position = tag.end
            handle(name: tag.name, attributes: tag.attributes, isEnd: isEnd, selfClosing: tag.selfClosing)
        }

        /// Where a comment's text starting at `start` ends, as a browser reads it: at "-->" or
        /// "--!>", or right away for "<!-->" and "<!--->". An unclosed comment hides only the rest
        /// of this definition.
        private func commentEnd(from start: Int) -> Int {
            if matches(">", at: start) { return start + 1 }
            if matches("->", at: start) { return start + 2 }
            // One pass, stopping at the first "--" that ends it.
            var index = start
            while let dashes = find("--", from: index) {
                if matches(">", at: dashes + 2) { return dashes + 3 }
                if matches("!>", at: dashes + 2) { return dashes + 4 }
                index = dashes + 1
            }
            return bytes.count
        }

        /// Reads a tag's name and attributes, honoring quotes, up to its ">". Nil if the definition
        /// ends first.
        /// `selfClosing` is a "/" read right before the ">", outside any value (in `a=b/>` the "/"
        /// belongs to the value).
        private func readTag(nameStart: Int) -> (name: String, attributes: [(String, String?)], end: Int, selfClosing: Bool)? {
            var index = nameStart
            while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "/"), bytes[index] != UInt8(ascii: ">") {
                index += 1
            }
            let name = String(decoding: bytes[nameStart ..< index], as: UTF8.self).lowercased()
            var attributes: [(String, String?)] = []
            var slashOutsideValue = false
            while index < bytes.count {
                let byte = bytes[index]
                if byte == UInt8(ascii: ">") {
                    let selfClosing = index > nameStart && bytes[index - 1] == UInt8(ascii: "/") && slashOutsideValue
                    return (name, attributes, index + 1, selfClosing)
                }
                slashOutsideValue = byte == UInt8(ascii: "/")
                if isSpace(byte) || byte == UInt8(ascii: "/") {
                    index += 1
                    continue
                }
                let attributeStart = index
                index += 1
                while index < bytes.count, !isSpace(bytes[index]), ![UInt8(ascii: "/"), UInt8(ascii: ">"), UInt8(ascii: "=")].contains(bytes[index]) {
                    index += 1
                }
                let attribute = String(decoding: bytes[attributeStart ..< index], as: UTF8.self).lowercased()
                var valueStart = index
                while valueStart < bytes.count, isSpace(bytes[valueStart]) { valueStart += 1 }
                guard valueStart < bytes.count, bytes[valueStart] == UInt8(ascii: "=") else {
                    attributes.append((attribute, nil))
                    continue
                }
                valueStart += 1
                while valueStart < bytes.count, isSpace(bytes[valueStart]) { valueStart += 1 }
                guard valueStart < bytes.count else { return nil }
                let quote = bytes[valueStart]
                if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                    // Quoted values may hold "<" and ">".
                    var valueEnd = valueStart + 1
                    while valueEnd < bytes.count, bytes[valueEnd] != quote { valueEnd += 1 }
                    guard valueEnd < bytes.count else { return nil }
                    attributes.append((attribute, String(decoding: bytes[valueStart + 1 ..< valueEnd], as: UTF8.self)))
                    index = valueEnd + 1
                } else {
                    var valueEnd = valueStart
                    while valueEnd < bytes.count, !isSpace(bytes[valueEnd]), bytes[valueEnd] != UInt8(ascii: ">") { valueEnd += 1 }
                    attributes.append((attribute, String(decoding: bytes[valueStart ..< valueEnd], as: UTF8.self)))
                    index = valueEnd
                }
            }
            return nil
        }

        // MARK: Writing

        private mutating func handle(name: String, attributes: [(String, String?)], isEnd: Bool, selfClosing: Bool) {
            if HTMLSanitizer.removedWithContents.contains(name) {
                // SVG and MathML honor "/>": `<svg/>` is already complete.
                if !isEnd, !(selfClosing && HTMLSanitizer.foreign.contains(name)) { skipPast(endTag: name) }
                return
            }
            guard let permitted = HTMLSanitizer.allowed[name] else { return }
            if isEnd {
                if droppedCount[name, default: 0] > 0, let index = dropped.lastIndex(of: name) {
                    // It ends, and anything left out inside it. Each is removed once, so the
                    // searches add up to linear time.
                    for name in dropped[index...] { droppedCount[name, default: 1] -= 1 }
                    dropped.removeSubrange(index...)
                    return
                }
                guard isOpen(name), let index = open.lastIndex(of: name) else { return }
                // A table opened inside the cell or row hides it from this end tag, as in a browser;
                // other elements open outside a table or cell are hidden from end tags inside it,
                // and a list item from one inside a nested list.
                let boundaries: Set<String> =
                    HTMLSanitizer.tableParts.contains(name) || name == "table" ? ["table"]
                    : name == "li" ? ["caption", "table", "td", "th", "ol", "ul"]
                    : ["caption", "table", "td", "th"]
                if open[(index + 1)...].contains(where: boundaries.contains) { return }
                closeDown(to: index)
                return
            }
            guard fitsTable(name) else { return }
            endImplied(by: name)
            let isVoid = HTMLSanitizer.voidElements.contains(name)
            guard isVoid || open.count < HTMLSanitizer.maxDepth else {
                dropped.append(name)
                droppedCount[name, default: 0] += 1
                return
            }
            var tag = "<" + name
            var spans: [String: Int] = [:]
            var seenAttributes: Set<String> = []
            for (attribute, value) in attributes
                where HTMLSanitizer.globalAttributes.contains(attribute) || permitted.contains(attribute) {
                guard !seenAttributes.contains(attribute) else { continue }
                guard let value else {
                    guard !HTMLSanitizer.valuedOnlyAttributes.contains(attribute) else { continue }
                    seenAttributes.insert(attribute)
                    tag += " " + attribute
                    continue
                }
                guard let safe = safeValue(value, of: attribute) else { continue }
                seenAttributes.insert(attribute)
                tag += " \(attribute)=\"\(safe)\""
                // The browser reads the first of each.
                if HTMLSanitizer.spanAttributes.contains(attribute), spans[attribute] == nil { spans[attribute] = Int(safe) }
            }
            guard fitsGrid(name, spans: spans) else { return }
            write(tag + ">")
            if !isVoid {
                open.append(name)
                openCount[name, default: 0] += 1
            }
            if name == "table" { openTables.append(TableGrid()) }
        }

        /// Whether this table part keeps the summed grid estimates across all tables within
        /// `maxGridSlots`. Left out otherwise, like a misplaced part; its text stays.
        private mutating func fitsGrid(_ name: String, spans: [String: Int]) -> Bool {
            guard var table = openTables.last else { return true }
            var widestRow = table.maxRowWidth
            switch name {
            case "tr":
                table.inImplicitRow = false
                table.advanceRow()
                widestRow = max(widestRow, table.currentRowColumns)
            case "td", "th":
                let colSpan = spans["colspan"] ?? 1, extraRows = (spans["rowspan"] ?? 1) - 1
                // A cell outside a row sits in a browser-synthesized implicit `<tr>`; consecutive
                // cells outside `<tr>` accumulate in the same implicit row until a row/group starts.
                if open.last != "tr", !table.inImplicitRow {
                    table.advanceRow()
                    table.inImplicitRow = true
                }
                table.currentRowColumns += colSpan
                table.currentGroupSpanRows = max(table.currentGroupSpanRows, table.currentGroupRows + extraRows)
                widestRow = max(widestRow, table.currentRowColumns)
                if extraRows > 0 {
                    for offset in 0 ..< extraRows {
                        if offset < table.carriedColumns.count {
                            table.carriedColumns[offset] += colSpan
                        } else {
                            table.carriedColumns.append(colSpan)
                        }
                        widestRow = max(widestRow, table.carriedColumns[offset])
                    }
                }
            case "colgroup":
                table.endRowGroup()
                let span = spans["span"] ?? 1
                table.definedColumns += span
                table.pendingColgroupSpan = span
            case "col":
                if open.last == "colgroup" {
                    // Replace the enclosing `<colgroup>`'s provisional span on its first child `<col>`.
                    table.definedColumns -= table.pendingColgroupSpan
                    table.pendingColgroupSpan = 0
                } else {
                    table.endRowGroup()
                }
                table.definedColumns += spans["span"] ?? 1
            case "tbody", "thead", "tfoot", "caption":
                table.endRowGroup()
                openTables[openTables.count - 1] = table
                return true
            default:
                return true
            }
            let columns = max(widestRow, table.definedColumns)
            // Every emitted row allocates at least one slot in WebKit even before any cells arrive.
            let chargedColumns = table.rows > 0 ? max(columns, 1) : columns
            let (rawSlots, mulOverflow) = table.rows.multipliedReportingOverflow(by: chargedColumns)
            guard !mulOverflow else { return false }
            let slots = max(table.slots, rawSlots)
            let delta = slots - table.slots
            let (nextTotal, addOverflow) = totalGridSlots.addingReportingOverflow(delta)
            guard !addOverflow, nextTotal <= HTMLSanitizer.maxGridSlots else { return false }
            table.maxRowWidth = widestRow
            table.slots = slots
            openTables[openTables.count - 1] = table
            totalGridSlots = nextTotal
            return true
        }

        /// Keeps tables the shape a browser builds: parts only inside a table, and only parts
        /// directly in one. What a browser would move out of a table, to close it somewhere else,
        /// is left out instead; its text stays.
        private mutating func fitsTable(_ name: String) -> Bool {
            // Table parts are only ever open inside a table.
            let nearest = isOpen("table") ? open.last { $0 == "table" || HTMLSanitizer.tableParts.contains($0) } : nil
            if HTMLSanitizer.tableParts.contains(name) { return nearest != nil }
            guard let nearest, HTMLSanitizer.tableStructure.contains(nearest) else { return true }
            // A table directly in a table ends the first, as in a browser.
            guard name == "table", let table = open.lastIndex(of: "table") else { return false }
            closeDown(to: table)
            return true
        }

        /// Ends what a browser would end before this element starts, so it isn't closed twice.
        private mutating func endImplied(by name: String) {
            // A link or nobr ends one that's still open.
            // Not across a table or cell, which a browser treats as a boundary.
            if name == "a" || name == "nobr", isOpen(name), let index = open.lastIndex(of: name),
               !open[(index + 1)...].contains(where: { ["caption", "table", "td", "th"].contains($0) }) {
                closeDown(to: index)
            }
            // A column group holds only columns; anything else that starts there ends it.
            if name != "col", open.last == "colgroup" { closeDown(to: open.count - 1) }
            // A row, column or section of the table ends the cell or caption it's started in.
            if HTMLSanitizer.tableParts.contains(name) {
                closeBack(to: ["caption", "td", "th"], stoppingAt: ["table"])
            }
            // A caption, column group or column outside one starts directly in the table, ending its
            // row and row group.
            if name == "caption" || name == "colgroup" || (name == "col" && open.last != "colgroup"),
               let table = open.lastIndex(of: "table"), table + 1 < open.count {
                closeDown(to: table + 1)
            }
            if ["rb", "rp", "rt"].contains(name), isOpen("ruby"), let ruby = open.lastIndex(of: "ruby") {
                while open.count - 1 > ruby, let last = open.last, HTMLSanitizer.impliedEnds.contains(last) {
                    closeDown(to: open.count - 1)
                }
            }
            switch name {
            case "li": closeBack(to: ["li"], stoppingAt: HTMLSanitizer.listItemScope)
            case "dd", "dt": closeBack(to: ["dd", "dt"], stoppingAt: HTMLSanitizer.listItemScope)
            case "tr": closeBack(to: ["tr"], stoppingAt: ["table", "tbody", "thead", "tfoot"])
            case "td", "th": closeBack(to: ["td", "th"], stoppingAt: ["tr", "table"])
            case "tbody", "thead", "tfoot": closeBack(to: ["tbody", "thead", "tfoot"], stoppingAt: ["table"])
            default: break
            }
            if HTMLSanitizer.closesParagraph.contains(name) {
                closeBack(to: ["p"], stoppingAt: HTMLSanitizer.paragraphScope)
            }
            // After the paragraph, as in a browser: a heading then ends a heading it's directly in.
            if HTMLSanitizer.headings.contains(name), let last = open.last, HTMLSanitizer.headings.contains(last) {
                closeDown(to: open.count - 1)
            }
        }

        private mutating func closeBack(to names: Set<String>, stoppingAt boundaries: Set<String>) {
            guard names.contains(where: isOpen) else { return }
            for index in open.indices.reversed() {
                if names.contains(open[index]) {
                    closeDown(to: index)
                    return
                }
                if boundaries.contains(open[index]) { return }
            }
        }

        private mutating func closeDown(to index: Int) {
            for name in open[index...].reversed() {
                write("</\(name)>")
                openCount[name, default: 1] -= 1
                if name == "table" {
                    openTables.removeLast()
                } else if name == "tbody" || name == "thead" || name == "tfoot", !openTables.isEmpty {
                    openTables[openTables.count - 1].endRowGroup()
                } else if name == "colgroup", !openTables.isEmpty {
                    openTables[openTables.count - 1].pendingColgroupSpan = 0
                }
            }
            open.removeSubrange(index...)
            // The element the dropped ones were inside has closed, and them with it.
            if open.count < HTMLSanitizer.maxDepth {
                dropped.removeAll()
                droppedCount.removeAll()
            }
        }

        private func isOpen(_ name: String) -> Bool {
            openCount[name, default: 0] > 0
        }

        /// The attribute value to write, escaped for double quotes, or nil to leave it out.
        private func safeValue(_ value: String, of attribute: String) -> String? {
            if attribute == "rowspan" {
                // Huge row spans make the table grid enormous; real tables span a few rows.
                let decoded = value.decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true, attributeContext: true)
                guard let rows = Int(decoded.trimmingCharacters(in: .whitespacesAndNewlines)), (1 ... 20).contains(rows) else { return nil }
                return String(rows)
            }
            if attribute == "colspan" || attribute == "span" {
                // Written as the number the grid budget counts; 1000 is the browser's own limit.
                let decoded = value.decodingHTMLEntities(legacyNamedEntities: true, semicolonlessNumeric: true, attributeContext: true)
                guard let columns = Int(decoded.trimmingCharacters(in: .whitespacesAndNewlines)), (1 ... 1000).contains(columns) else { return nil }
                return String(columns)
            }
            if attribute == "style" {
                // Fully escaped: the browser must not decode anything, like a bare "&#59", into CSS.
                let style = Self.safeStyle(value.decodingHTMLEntities())
                return style.isEmpty ? nil : HTML.escape(style)
            }
            if attribute == "href" || attribute == "src" {
                // Classified as the browser will read it ("https&#58;//…" is "https://…"), then
                // written escaped once.
                // Browsers drop tabs and newlines anywhere in a URL, and spaces or C0 controls around it.
                let decoded = value.decodingHTMLEntities(
                    legacyNamedEntities: true,
                    semicolonlessNumeric: true,
                    attributeContext: true
                ).unicodeScalars.filter { !["\t", "\n", "\r"].contains($0) }
                let url = String(String.UnicodeScalarView(decoded)).trimmingCharacters(in: CharacterSet(charactersIn: "\u{0}" ... " "))
                guard !url.isEmpty else { return nil }
                if let scheme = Self.scheme(of: url) {
                    let schemes = attribute == "href" ? HTMLSanitizer.linkSchemes : HTMLSanitizer.sourceSchemes
                    guard schemes.contains(scheme) else { return nil }
                    // A dictionary's own lookup links get the same encoding as ours, so a word like
                    // "Thesaurus:größe" isn't read as a host and port.
                    if attribute == "href", scheme == DefinitionRenderer.lookupScheme {
                        // Only the "//" after "bword:" goes: a word can itself start with "/".
                        var word = url.unicodeScalars.drop { $0 != ":" }.dropFirst()
                        if word.starts(with: "//".unicodeScalars) { word = word.dropFirst(2) }
                        let rawWord = String(word)
                        return DefinitionRenderer.lookupLink(for: rawWord.removingPercentEncoding ?? rawWord)
                    }
                    if attribute == "src", scheme == "data" {
                        let media = String(url.unicodeScalars.drop { $0 != ":" }.dropFirst()).lowercased()
                        guard media.hasPrefix("image/") || media.hasPrefix("audio/") else { return nil }
                    }
                    if scheme == DefinitionRenderer.resourceScheme {
                        guard let resourceBase else { return nil }
                        let afterScheme = url.unicodeScalars.drop { $0 != ":" }
                        let expectedSuffix = resourceBase.unicodeScalars.drop { $0 != ":" }
                        guard afterScheme.starts(with: expectedSuffix), afterScheme.count > expectedSuffix.count else { return nil }
                    }
                    return HTML.escape(url)
                }
                // Reject protocol-relative URLs (`//example.com/...`) by UTF-8 bytes so combining marks can't bypass it.
                guard !url.utf8.starts(with: "//".utf8) else { return nil }
                if url.unicodeScalars.first == "#" {
                    return attribute == "href" ? HTML.escape(url) : nil
                }
                guard let resourceBase else { return nil }
                let path = url.unicodeScalars.first == "/" ? String(url.unicodeScalars.dropFirst()) : url
                guard !path.isEmpty else { return nil }
                if attribute == "src" || HTML.resourceKind(forPath: path.removingPercentEncoding ?? path) != "other" {
                    return HTML.escape(resourceBase + path)
                }
                // Already escaped for the attribute.
                return DefinitionRenderer.lookupLink(for: path.removingPercentEncoding ?? path)
            }
            return Self.escapeKeepingEntities(value)
        }

        /// Escapes `"`, `<` and `>` by Unicode scalar: a `"` followed by a combining mark is one
        /// `Character` that wouldn't match `"`, and would end the attribute. `&` stays, so the
        /// value's own entities are kept as they are.
        private static func escapeKeepingEntities(_ value: String) -> String {
            var result = ""
            result.reserveCapacity(value.utf8.count)
            for scalar in value.unicodeScalars {
                switch scalar {
                case "\"": result += "&quot;"
                case "<": result += "&lt;"
                case ">": result += "&gt;"
                default: result.unicodeScalars.append(scalar)
                }
            }
            return result
        }

        /// The declarations whose property is allowed and whose value has no escapes or URLs.
        private static func safeStyle(_ style: String) -> String {
            style.unicodeScalars.split(separator: ";").compactMap { rawDeclaration -> String? in
                guard let colon = rawDeclaration.firstIndex(of: ":") else { return nil }
                let property = String(rawDeclaration[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(rawDeclaration[rawDeclaration.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                let lowered = value.lowercased()
                guard HTMLSanitizer.styleProperties.contains(property), !value.isEmpty,
                      !value.unicodeScalars.contains("\\"), !value.unicodeScalars.contains("&"),
                      !Self.containsASCII(lowered, "url("), !Self.containsASCII(lowered, "expression("),
                      !Self.containsASCII(value, "/*"),
                      // Nested percentage padding also takes a browser seconds to lay out.
                      !(property.hasPrefix("padding") && value.unicodeScalars.contains("%")),
                      !Self.isHuge(lowered)
                else { return nil }
                return "\(property):\(value)"
            }
            .joined(separator: ";")
        }

        /// Lengths big enough to push the rest of the page past what a browser can lay out
        /// (`1e30px`, `infinity`, five digits or more), or computed ones: only colour functions are
        /// kept. Hex colours are left out of the count.
        private static func isHuge(_ value: String) -> Bool {
            let withoutColours = value
                .replacingOccurrences(of: "#[0-9a-f]+", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\b(rgba?|hsla?)\\(", with: "", options: .regularExpression)
            return withoutColours.unicodeScalars.contains("(")
                || withoutColours.range(of: "[0-9]e[+-]?[0-9]|infinity|[0-9]{5,}", options: .regularExpression) != nil
        }

        private static func containsASCII(_ text: String, _ needle: String) -> Bool {
            let haystack = Array(text.utf8)
            let pattern = Array(needle.utf8)
            guard !pattern.isEmpty, pattern.count <= haystack.count else { return false }
            for start in 0 ... (haystack.count - pattern.count) {
                var offset = 0
                while offset < pattern.count, haystack[start + offset] == pattern[offset] { offset += 1 }
                if offset == pattern.count { return true }
            }
            return false
        }

        private static func scheme(of url: String) -> String? {
            let scalars = url.unicodeScalars
            guard let colon = scalars.firstIndex(of: ":") else { return nil }
            let scheme = scalars[..<colon]
            guard let first = scheme.first, isASCIIAlpha(first),
                  scheme.allSatisfy({ isASCIIAlpha($0) || isASCIIDigit($0) || $0 == "+" || $0 == "." || $0 == "-" })
            else { return nil }
            return String(scheme).lowercased()
        }

        private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
            (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        }

        private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
            scalar.value >= 0x30 && scalar.value <= 0x39
        }

        /// Moves past the end tag of an element dropped with its contents, or to the end. Inner
        /// elements of the same name are counted, unless the element is raw text.
        private mutating func skipPast(endTag name: String) {
            guard !HTMLSanitizer.rawText.contains(name) else {
                skipRawText(endTag: name)
                return
            }
            // Parsed contents: read them tag by tag, honoring quotes, comments, and HTML vs foreign
            // (SVG/MathML) namespaces. Integration-point elements stay in their foreign namespace
            // for CDATA tokenization while their child tags follow HTML rules.
            var namespaces = HTMLNamespaceStack(rootTag: name)

            while let found = find(UInt8(ascii: "<"), from: position) {
                if matches("<!--", at: found) {
                    position = commentEnd(from: found + 4)
                    continue
                }
                // In SVG or MathML (including integration points themselves), CDATA is text.
                if namespaces.inForeignNode, matches("<![CDATA[", at: found) {
                    position = find("]]>", from: found + 9).map { $0 + 3 } ?? bytes.count
                    continue
                }
                // <!DOCTYPE …>, <?xml …?> and other bogus comments end at the first ">", as outside.
                if matches("<!", at: found) || matches("<?", at: found) {
                    position = find(">", from: found + 2).map { $0 + 1 } ?? bytes.count
                    continue
                }
                let isEnd = matches("</", at: found)
                let nameStart = found + (isEnd ? 2 : 1)
                guard nameStart < bytes.count, isLetter(bytes[nameStart]) else {
                    if isEnd, nameStart < bytes.count {
                        position = find(">", from: nameStart).map { $0 + 1 } ?? bytes.count
                        continue
                    }
                    position = found + 1
                    continue
                }
                guard let tag = readTag(nameStart: nameStart) else { break }
                if !namespaces.isAtForeignBreakoutBoundary {
                    let hasFontBreakoutAttr = !isEnd && tag.name == "font"
                        && tag.attributes.contains { HTMLNamespaceStack.fontBreakoutAttributes.contains($0.0) }
                    if HTMLNamespaceStack.isForeignBreakout(
                        tagName: tag.name,
                        isEnd: isEnd,
                        hasFontBreakoutAttribute: hasFontBreakoutAttr
                    ) {
                        namespaces.breakOutOfForeignContent()
                        if namespaces.isEmpty {
                            // Token exited the removed foreign subtree: leave it at `found` for
                            // `Cleaner.run()` to process as ordinary HTML.
                            position = found
                            return
                        }
                        position = tag.end
                        if isEnd {
                            namespaces.pop(endTag: tag.name)
                            if namespaces.isEmpty { return }
                        } else {
                            namespaces.pushStartTag(tag.name, rootTag: name)
                        }
                        continue
                    }
                }
                position = tag.end
                if isEnd {
                    namespaces.pop(endTag: tag.name)
                    if namespaces.isEmpty { return }
                    continue
                }
                let usesHTMLRules = namespaces.usesHTMLRules(forChildTag: tag.name)
                // Inside foreign content (or on `<svg/>`/`<math/>`), `/>` closes the element without pushing.
                if (!usesHTMLRules || HTMLSanitizer.foreign.contains(tag.name)), tag.selfClosing { continue }
                // Only HTML child-parsing mode opens raw-text parsing for `<style>`, `<script>`, etc.;
                // in SVG/MathML `<style>` stays in foreign content so CDATA inside it is honored.
                if usesHTMLRules, HTMLSanitizer.rawText.contains(tag.name) {
                    skipRawText(endTag: tag.name)
                    continue
                }
                let encoding = tag.name == "annotation-xml"
                    ? tag.attributes.first(where: { $0.0 == "encoding" })?.1?.decodingHTMLEntities(
                        legacyNamedEntities: true,
                        semicolonlessNumeric: true,
                        attributeContext: true
                    )
                    : nil
                namespaces.pushStartTag(tag.name, rootTag: name, encoding: encoding)
            }
            position = bytes.count
        }

        /// Raw text ends at the first end tag of its name, whatever comes before.
        private mutating func skipRawText(endTag name: String) {
            // Nothing ends `<plaintext>`, not even "</plaintext>".
            guard name != "plaintext" else {
                position = bytes.count
                return
            }
            let closing = Array("</\(name)".utf8)
            var index = position
            while let found = find(closing, from: index, ignoringCase: true) {
                let after = found + closing.count
                if after >= bytes.count || isSpace(bytes[after]) || bytes[after] == UInt8(ascii: ">") || bytes[after] == UInt8(ascii: "/") {
                    // Read as a tag, so a ">" inside a quoted attribute doesn't end it early.
                    position = readTag(nameStart: found + 2)?.end ?? bytes.count
                    return
                }
                index = after
            }
            position = bytes.count
        }

        // MARK: Bytes

        private mutating func write(_ text: String) {
            output.append(contentsOf: text.utf8)
        }

        private func matches(_ text: String, at index: Int) -> Bool {
            matches(Array(text.utf8), at: index, ignoringCase: false)
        }

        private func matches(_ pattern: [UInt8], at index: Int, ignoringCase: Bool) -> Bool {
            guard index + pattern.count <= bytes.count else { return false }
            return zip(bytes[index ..< index + pattern.count], pattern).allSatisfy {
                Self.fold($0, ignoringCase) == Self.fold($1, ignoringCase)
            }
        }

        private func find(_ byte: UInt8, from start: Int) -> Int? {
            guard start < bytes.count else { return nil }
            return bytes[start...].firstIndex(of: byte)
        }

        private func find(_ text: String, from index: Int) -> Int? {
            find(Array(text.utf8), from: index, ignoringCase: false)
        }

        private func find(_ pattern: [UInt8], from start: Int, ignoringCase: Bool) -> Int? {
            guard !pattern.isEmpty, start + pattern.count <= bytes.count else { return nil }
            var index = start
            while index + pattern.count <= bytes.count {
                var offset = 0
                while offset < pattern.count, Self.fold(bytes[index + offset], ignoringCase) == Self.fold(pattern[offset], ignoringCase) {
                    offset += 1
                }
                if offset == pattern.count { return index }
                index += 1
            }
            return nil
        }

        private static func fold(_ byte: UInt8, _ ignoringCase: Bool) -> UInt8 {
            ignoringCase && byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte + 32 : byte
        }

        private func isLetter(_ byte: UInt8) -> Bool {
            (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
        }

        private func isSpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
        }
    }
}

/// Tracks HTML vs foreign (SVG/MathML) element namespaces according to HTML5 integration points:
/// integration-point elements stay in their foreign namespace for CDATA tokenization, while their
/// child start tags are parsed under HTML rules.
struct HTMLNamespaceStack {
    enum Namespace { case html, svg, mathml }

    private static let svgHTMLIntegrationPoints: Set<String> = ["foreignobject", "desc", "title"]
    private static let mathMLTextIntegrationPoints: Set<String> = ["mi", "mo", "mn", "ms", "mtext"]
    private static let htmlVoidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    /// HTML5 §13.2.6.5 start tags that break out of foreign content (SVG/MathML) back to HTML.
    static let foreignBreakoutStartTags: Set<String> = [
        "b", "big", "blockquote", "body", "br", "center", "code", "dd", "div", "dl", "dt", "em",
        "embed", "h1", "h2", "h3", "h4", "h5", "h6", "head", "hr", "i", "img", "li", "listing",
        "menu", "meta", "nobr", "ol", "p", "pre", "ruby", "s", "small", "span", "strong",
        "strike", "sub", "sup", "table", "tt", "u", "ul", "var",
    ]
    static let foreignBreakoutEndTags: Set<String> = ["br", "p"]
    static let fontBreakoutAttributes: Set<String> = ["color", "face", "size"]
    /// HTML5 §13.2.4.2 "special" HTML elements that block unmatched "any other end tag" in body mode.
    private static let htmlSpecialElements: Set<String> = [
        "address", "applet", "area", "article", "aside", "base", "basefont", "bgsound",
        "blockquote", "body", "br", "button", "caption", "center", "col", "colgroup", "dd",
        "details", "dir", "div", "dl", "dt", "embed", "fieldset", "figcaption", "figure",
        "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head",
        "header", "hgroup", "hr", "html", "iframe", "img", "input", "keygen", "li", "link",
        "listing", "main", "marquee", "menu", "meta", "nav", "noembed", "noframes", "noscript",
        "object", "ol", "p", "param", "plaintext", "pre", "script", "search", "section",
        "select", "source", "style", "summary", "table", "tbody", "td", "template", "textarea",
        "tfoot", "th", "thead", "title", "tr", "track", "ul", "wbr", "xmp",
    ]
    /// HTML5 §13.2.4.2 element-scope boundary markers (in addition to all foreign-namespace nodes).
    private static let htmlScopeMarkers: Set<String> = [
        "applet", "caption", "html", "marquee", "object", "table", "td", "template", "th",
    ]
    /// HTML5 §13.2.4.2 table-scope boundary markers (in addition to all foreign-namespace nodes).
    private static let htmlTableScopeMarkers: Set<String> = ["html", "table", "template"]
    /// HTML5 §13.2.6.4.7 block end tags that pop elements in element scope (or button/list-item scope
    /// for `p`/`li`) rather than stopping at every special element like `<p>` or `<div>`.
    private static let htmlScopeEndTags: Set<String> = [
        "address", "article", "aside", "blockquote", "button", "center", "dd", "details",
        "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer",
        "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "li", "listing",
        "main", "menu", "nav", "ol", "p", "pre", "search", "section", "summary", "ul",
    ]
    /// HTML5 table-structure end tags checked against table scope.
    private static let htmlTableScopeEndTags: Set<String> = [
        "caption", "table", "tbody", "td", "template", "tfoot", "th", "thead", "tr",
    ]
    /// HTML5 §13.2.6.4.7 heading end tags, which match any open `h1`–`h6` in element scope.
    private static let htmlHeadingTags: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    private var stack: [(tag: String, ns: Namespace, htmlIntegration: Bool)] = []
    /// Stack of open indices per tag name, enabling O(1) last-occurrence lookup.
    private var tagIndices: [String: [Int]] = [:]
    /// Stack of indices that block "any other end tag" in body mode (foreign nodes and HTML special elements).
    private var htmlBlockerIndices: [Int] = []
    /// Stack of indices that bound HTML element scope (foreign nodes and `htmlScopeMarkers`).
    private var htmlScopeMarkerIndices: [Int] = []
    /// Stack of indices that bound HTML table scope (foreign nodes and `htmlTableScopeMarkers`).
    private var htmlTableScopeMarkerIndices: [Int] = []
    private var foreignCount = 0

    var isEmpty: Bool { stack.isEmpty }
    var currentNodeNS: Namespace { stack.last?.ns ?? .html }
    var inForeignNode: Bool { currentNodeNS != .html }
    var isInsideForeignSubtree: Bool { foreignCount > 0 }
    var isAtForeignBreakoutBoundary: Bool {
        guard let top = stack.last else { return true }
        if top.ns == .html || top.htmlIntegration { return true }
        return top.ns == .mathml && Self.mathMLTextIntegrationPoints.contains(top.tag)
    }

    static func isForeignBreakout(tagName: String, isEnd: Bool, hasFontBreakoutAttribute: Bool) -> Bool {
        if isEnd { return foreignBreakoutEndTags.contains(tagName) }
        if foreignBreakoutStartTags.contains(tagName) { return true }
        return tagName == "font" && hasFontBreakoutAttribute
    }

    mutating func breakOutOfForeignContent() {
        while !stack.isEmpty {
            popLast()
            if isAtForeignBreakoutBoundary { break }
        }
    }

    init() {}

    init(rootTag: String) {
        let ns: Namespace = rootTag == "svg" ? .svg : rootTag == "math" ? .mathml : .html
        push(tag: rootTag, ns: ns, htmlIntegration: false)
    }

    func usesHTMLRules(forChildTag tagName: String) -> Bool {
        guard let top = stack.last else { return true }
        if top.ns == .html || top.htmlIntegration { return true }
        if top.ns == .mathml {
            // HTML5 §13.2.6.5: `<svg>` directly inside MathML `<annotation-xml>` uses HTML rules.
            if top.tag == "annotation-xml", tagName == "svg" { return true }
            return Self.mathMLTextIntegrationPoints.contains(top.tag)
                && tagName != "mglyph" && tagName != "malignmark"
        }
        return false
    }

    mutating func pop(endTag tagName: String) {
        guard let top = stack.last else { return }
        if top.ns == .html {
            // HTML5 §13.2.6.4.7: `</h1>`–`</h6>` close the nearest open `h1`–`h6` in element scope,
            // even when its heading level differs.
            if Self.htmlHeadingTags.contains(tagName) {
                guard let matchIndex = Self.htmlHeadingTags.compactMap({ name -> Int? in
                    guard let index = tagIndices[name]?.last, stack[index].ns == .html else { return nil }
                    return index
                }).max() else { return }
                if let marker = htmlScopeMarkerIndices.last, marker > matchIndex { return }
                popFrom(matchIndex)
                return
            }
            guard let matchIndex = tagIndices[tagName]?.last, stack[matchIndex].ns == .html else { return }
            // HTML5 body-mode end tags match only an HTML-namespace element and respect their scope
            // boundary, checked in O(1) via marker index stacks.
            if Self.htmlTableScopeEndTags.contains(tagName) {
                if let marker = htmlTableScopeMarkerIndices.last, marker > matchIndex { return }
            } else if Self.htmlScopeEndTags.contains(tagName) {
                if let marker = htmlScopeMarkerIndices.last, marker > matchIndex { return }
                if tagName == "p", let button = tagIndices["button"]?.last, button > matchIndex { return }
                if tagName == "li",
                   (tagIndices["ol"]?.last.map { $0 > matchIndex } ?? false) ||
                   (tagIndices["ul"]?.last.map { $0 > matchIndex } ?? false) {
                    return
                }
            } else if let lastBlocker = htmlBlockerIndices.last, lastBlocker > matchIndex {
                return
            }
            popFrom(matchIndex)
            return
        }
        guard let matchIndex = tagIndices[tagName]?.last else { return }
        popFrom(matchIndex)
    }

    private mutating func popFrom(_ index: Int) {
        while stack.count > index { popLast() }
    }

    private mutating func popLast() {
        let poppedIndex = stack.count - 1
        let popped = stack.removeLast()
        tagIndices[popped.tag]?.removeLast()
        if tagIndices[popped.tag]?.isEmpty == true { tagIndices.removeValue(forKey: popped.tag) }
        if htmlBlockerIndices.last == poppedIndex { htmlBlockerIndices.removeLast() }
        if htmlScopeMarkerIndices.last == poppedIndex { htmlScopeMarkerIndices.removeLast() }
        if htmlTableScopeMarkerIndices.last == poppedIndex { htmlTableScopeMarkerIndices.removeLast() }
        if popped.ns != .html { foreignCount -= 1 }
    }

    mutating func pushStartTag(_ tagName: String, rootTag: String? = nil, encoding: String? = nil) {
        let htmlRules = usesHTMLRules(forChildTag: tagName)
        let childNS: Namespace?
        if htmlRules {
            if tagName == "svg" {
                childNS = .svg
            } else if tagName == "math" {
                childNS = .mathml
            } else if (foreignCount > 0 && !Self.htmlVoidElements.contains(tagName)) || tagName == rootTag {
                childNS = .html
            } else {
                childNS = nil
            }
        } else {
            childNS = currentNodeNS
        }
        if let childNS {
            let htmlIntegration: Bool
            switch childNS {
            case .html:
                htmlIntegration = false
            case .svg:
                htmlIntegration = Self.svgHTMLIntegrationPoints.contains(tagName)
            case .mathml:
                htmlIntegration = tagName == "annotation-xml" && Self.isHTMLAnnotationEncoding(encoding)
            }
            push(tag: tagName, ns: childNS, htmlIntegration: htmlIntegration)
        }
    }

    private static func isHTMLAnnotationEncoding(_ encoding: String?) -> Bool {
        guard let lowered = encoding?.lowercased() else { return false }
        return lowered == "text/html" || lowered == "application/xhtml+xml"
    }

    private mutating func push(tag: String, ns: Namespace, htmlIntegration: Bool) {
        let pushedIndex = stack.count
        stack.append((tag, ns, htmlIntegration))
        tagIndices[tag, default: []].append(pushedIndex)
        if ns != .html || Self.htmlSpecialElements.contains(tag) {
            htmlBlockerIndices.append(pushedIndex)
        }
        if ns != .html || Self.htmlScopeMarkers.contains(tag) {
            htmlScopeMarkerIndices.append(pushedIndex)
        }
        if ns != .html || Self.htmlTableScopeMarkers.contains(tag) {
            htmlTableScopeMarkerIndices.append(pushedIndex)
        }
        if ns != .html { foreignCount += 1 }
    }
}
