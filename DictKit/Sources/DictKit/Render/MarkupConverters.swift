import Foundation

/// XDXF (used by many StarDict conversions) to HTML.
enum XDXF {
    private static let spanClasses: [String: String] = [
        "k": "k", "ex": "ex", "ex_orig": "ex-orig", "ex_tran": "ex-tran", "co": "co", "dtrn": "dtrn", "pos": "pos",
        "gr": "gr", "tense": "gr", "sr": "sr", "syn": "syn", "ant": "ant", "def": "def", "deftext": "deftext",
        "categ": "co", "opt": "co", "nu": "co", "etm": "etm",
    ]

    static func toHTML(_ markup: String, resourceBase: String? = nil) -> String {
        // Strip comments outside CDATA and flatten CDATA sections to escaped text before converting
        // <kref> and generic XDXF tags.
        let text = HTML.preprocessXML(markup)
            .replacingOccurrences(of: "\r\n", with: "\n")
            // Separate adjacent <ex_orig>/<ex_tran> children when no explicit line break or text separates them.
            .replacingOccurrences(
                of: "(</ex_(?:orig|tran)\\s*>)[ \\t]*(?=<ex_(?:orig|tran)(?:\\s+(?:[^<>\"']|\"[^\"<]*\"|'[^'<]*')*+)?(?<!/)>)",
                with: "$1<br>",
                options: [.regularExpression, .caseInsensitive]
            )
            // The body stops at the next `<kref`, so unclosed ones don't each scan to the end.
            .replacingMatches(of: "<kref\\b((?:[^<>\"']|\"[^\"<]*\"|'[^'<]*')*+)>((?:(?!</?kref\\b)[\\s\\S])*?)</kref\\s*>", options: .caseInsensitive) { groups in
                let label = groups[2]
                let target = HTML.attribute("k", in: groups[1])?.decodingHTMLEntities(htmlNumericMapping: false)
                    ?? HTML.stripTags(label, htmlNumericMapping: false)
                return "<a href=\"\(DefinitionRenderer.lookupLink(for: target))\">\(label)</a>"
            }

        let mapped = HTML.mapTags(text) { name, isClosing, attributes in
            // An empty element (`<c c="red"/>`) formats nothing; `<br/>` and self-closing `<rref .../>` stay.
            if name != "br", name != "rref", attributes.trimmingCharacters(in: .whitespaces).hasSuffix("/") { return "" }
            switch name {
            case "b", "i", "u", "sub", "sup", "tt", "big", "small", "blockquote", "a", "br", "abbr", "rref":
                return nil
            case "abr":
                return isClosing ? "</abbr>" : "<abbr>"
            case "tr":
                return isClosing ? "]</span>" : "<span class=\"tr\">["
            case "c":
                if isClosing { return "</span>" }
                if let color = HTML.attribute("c", in: attributes)?.decodingHTMLEntities(htmlNumericMapping: false),
                   !color.isEmpty,
                   color.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "#" }) {
                    return "<span style=\"color:\(color)\">"
                }
                return "<span class=\"c\">"
            case "iref":
                if isClosing { return "</a>" }
                // The attribute's own entities decoded first, so "&amp;" isn't escaped twice.
                return "<a href=\"\(HTML.escape(HTML.attribute("href", in: attributes)?.decodingHTMLEntities(htmlNumericMapping: false) ?? "#"))\">"
            case "xdxf", "ar", "head", "full_name", "description", "meta_info", "lexicon":
                return ""
            default:
                if let className = spanClasses[name] {
                    let element = (name == "def" || name == "ex") ? "div" : "span"
                    return isClosing ? "</\(element)>" : "<\(element) class=\"\(className)\">"
                }
                // Left for the sanitizer to drop with their contents.
                if HTMLSanitizer.removedWithContents.contains(name) { return nil }
                // Unknown XDXF tags: drop the tag, keep the text.
                return ""
            }
        }
        // Convert paired and self-closing <rref> after generic tag mapping so emitted media tags stay intact.
        let rrefPattern = "<rref\\b((?:[^<>\"'/]|/(?!>)|\"[^\"<]*\"|'[^'<]*')*+)(?:/>|>((?:(?!</?rref\\b)[\\s\\S])*?)</rref\\s*>)"
        let html = mapped.replacingMatches(of: rrefPattern, options: .caseInsensitive) { groups in
            let attrs = HTML.attributes(in: groups[1]).mapValues { $0.decodingHTMLEntities(htmlNumericMapping: false) }
            let rawContent = groups[2]
            let rawLctn = attrs["lctn"]
            let lctn = rawLctn.flatMap { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r")).isEmpty ? nil : $0 }
            // Preserve filename characters (such as U+00A0) instead of applying plain-text whitespace folding.
            let bodyPath = rawContent
                .replacingOccurrences(of: HTML.tagPattern, with: "", options: .regularExpression)
                .decodingHTMLEntities(htmlNumericMapping: false)
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r"))
            let path = lctn ?? bodyPath
            let declaredType = attrs["type"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let startValue = attrs["start"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sizeValue = attrs["size"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasNonZeroStart = startValue.map { !$0.isEmpty && UInt64($0) != 0 } ?? false
            let hasExplicitSize = !(sizeValue?.isEmpty ?? true)
            let hasByteRange = hasNonZeroStart || hasExplicitSize
            let kind: String
            if let declaredType, !declaredType.isEmpty {
                if declaredType == "image" || declaredType == "img" || declaredType.hasPrefix("image/") {
                    kind = "img"
                } else if declaredType == "sound" || declaredType == "snd" || declaredType == "audio" || declaredType.hasPrefix("audio/") {
                    kind = "snd"
                } else {
                    kind = "other"
                }
            } else {
                kind = HTML.resourceKind(forPath: path)
            }
            // Resource loading serves whole files; keep byte-range slices as text until range loading exists.
            if !hasByteRange,
               let resourceBase,
               let rendered = DefinitionRenderer.resourceHTML(kind: kind, path: path, base: resourceBase) {
                return rendered
            }
            if !rawContent.isEmpty {
                return "<span class=\"rref\">\(rawContent)</span>"
            }
            return path.isEmpty ? "" : "<span class=\"rref\">\(HTML.escape(path))</span>"
        }
        return HTML.lineBreaksInText(html.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Pango markup (GTK's rich text) to HTML.
enum Pango {
    static func toHTML(_ markup: String) -> String {
        let html = HTML.mapTags(HTML.preprocessXML(markup)) { name, isClosing, attributes in
            // An empty element (`<span … />`) formats nothing; `<br/>` is still a break.
            if name != "br", attributes.trimmingCharacters(in: .whitespaces).hasSuffix("/") { return "" }
            switch name {
            case "b", "i", "u", "s", "sub", "sup", "small", "big", "tt", "br":
                return nil
            case "span":
                if isClosing { return "</span>" }
                // Read once per tag, with XML character references decoded literally.
                let values = HTML.attributes(in: attributes).mapValues { $0.decodingHTMLEntities(htmlNumericMapping: false) }
                var styles: [String] = []
                if let color = (values["foreground"] ?? values["fgcolor"] ?? values["color"]).map(Self.cssColor), isSafeCSSValue(color) {
                    styles.append("color:\(color)")
                }
                if let weight = values["weight"] ?? values["font_weight"], isSafeCSSValue(weight) {
                    styles.append("font-weight:\(Self.cssWeights[weight.lowercased()] ?? weight)")
                }
                if let style = (values["style"] ?? values["font_style"])?.lowercased(), ["italic", "oblique", "normal"].contains(style) {
                    styles.append("font-style:\(style)")
                }
                if let underline = values["underline"]?.lowercased(), !underline.isEmpty, underline != "none" {
                    styles.append("text-decoration:underline")
                    switch underline {
                    case "double", "double_line":
                        styles.append("text-decoration-style:double")
                    case "error":
                        styles.append("text-decoration-style:wavy")
                    default:
                        break
                    }
                }
                return styles.isEmpty ? "<span>" : "<span style=\"\(styles.joined(separator: ";"))\">"
            default:
                // Left for the sanitizer to drop with their contents; other tags go, keeping their text.
                return HTMLSanitizer.removedWithContents.contains(name) ? nil : ""
            }
        }
        return HTML.lineBreaksInText(html.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Pango's named weights as CSS numbers; numbers and "bold"/"normal" pass through.
    private static let cssWeights = [
        "thin": "100", "ultralight": "200", "light": "300", "semilight": "350", "book": "380", "medium": "500",
        "semibold": "600", "ultrabold": "800", "heavy": "900", "ultraheavy": "1000",
    ]

    /// Pango also writes "#rrrgggbbb" and "#rrrrggggbbbb"; CSS takes the top two digits of each.
    private static func cssColor(_ color: String) -> String {
        guard color.unicodeScalars.first == "#" else { return color }
        let digits = String(color.unicodeScalars.dropFirst())
        guard digits.count == 9 || digits.count == 12, digits.allSatisfy(\.isHexDigit) else { return color }
        let width = digits.count / 3
        return "#" + (0 ..< 3).map { channel in
            digits.dropFirst(channel * width).prefix(2)
        }.joined()
    }

    private static func isSafeCSSValue(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "#" }
    }
}

/// Minimal MediaWiki markup: links, bold and italic.
enum WikiMarkup {
    static func toHTML(_ text: String) -> String {
        var html = HTML.escapeMultiline(text)
        var links: [String] = []
        var marker: String?
        let terminator = "\u{E001}"

        func linkPlaceholder(target: String, label: String) -> String {
            if marker == nil {
                marker = String(decoding: HTML.uniqueMarker(prefix: "\u{E000}WL", absentFrom: Array(html.utf8)), as: UTF8.self)
            }
            let id = links.count
            // Emphasize each link label in isolation so unmatched apostrophes cannot cross `</a>`.
            links.append("<a href=\"\(DefinitionRenderer.lookupLink(for: target))\">\(emphasize(label))</a>")
            return "\(marker!)\(id)\(terminator)"
        }

        // Links first, so a target like "a''b''" is looked up as written; placeholders keep each
        // link opaque while surrounding text receives emphasis. A target can't span lines ("<br>").
        html = html.replacingMatches(of: "\\[\\[([^\\[\\]|<]+)\\|([^\\[\\]]+)\\]\\]") { groups in
            linkPlaceholder(target: groups[1].decodingHTMLEntities(), label: groups[2])
        }
        html = html.replacingMatches(of: "\\[\\[([^\\[\\]<]+)\\]\\]") { groups in
            linkPlaceholder(target: groups[1].decodingHTMLEntities(), label: groups[1])
        }
        html = emphasize(html)
        if let marker, !links.isEmpty {
            let escapedMarker = NSRegularExpression.escapedPattern(for: marker)
            let escapedTerminator = NSRegularExpression.escapedPattern(for: terminator)
            html = html.replacingMatches(of: "\(escapedMarker)([0-9]+)\(escapedTerminator)") { groups in
                if let index = Int(groups[1]), index < links.count { return links[index] }
                return groups[0]
            }
        }
        return html
    }

    private static func emphasize(_ fragment: String) -> String {
        fragment
            .replacingOccurrences(of: "'''(.+?)'''", with: "<b>$1</b>", options: .regularExpression)
            .replacingOccurrences(of: "''(.+?)''", with: "<i>$1</i>", options: .regularExpression)
    }
}
