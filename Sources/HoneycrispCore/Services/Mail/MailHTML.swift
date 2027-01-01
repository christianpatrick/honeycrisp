import Foundation

/// Turns an email's HTML part into text an assistant can read without
/// losing what the plain version leaves out: link addresses, image
/// descriptions, list bullets, and table cells (GH-24). It only reads the
/// string it is given, and a server-hosted image stays a link. A bracket in
/// the sender's own text gets a backslash, so one without is always ours.
struct MailHTML {
    /// Where an image that came with the email lives.
    enum EmbeddedImage {
        case contentID(String)
        case data(Data)
    }

    struct Rendered: Equatable {
        let text: String
        /// Server-hosted images written as links.
        let linkedImages: Int
    }

    /// marker names each embedded image where it sits in the text.
    static func render(
        _ html: String, marker: (EmbeddedImage, _ description: String?) -> String
    ) -> Rendered {
        var renderer = MailHTML(html)
        renderer.run(marker: marker)
        return Rendered(
            text: renderer.lines.joined(separator: "\n"), linkedImages: renderer.linkedImages)
    }

    /// Image descriptions and file names, short enough to sit in a marker.
    static func description(_ raw: String?) -> String? {
        guard let raw else { return nil }
        // By scalar, because a combining accent would hide a bracket.
        let words = raw.unicodeScalars
            .split { $0.properties.isWhitespace || markup.contains($0) }
            .map { String($0) }
        let text = String(words.joined(separator: " ").prefix(200))
        return text.isEmpty ? nil : text
    }

    /// Puts a backslash before the characters links and markers are made of,
    /// so text from the sender cannot pass for one Honeycrisp wrote.
    static func escaped(text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if markup.contains(scalar) { result.append("\\") }
            result.append(scalar)
        }
        return String(result)
    }

    private static let markup: Set<Unicode.Scalar> = ["[", "]", "\\"]

    // MARK: - State

    /// Ends a table cell inside a line. The line becomes "a | b" once it is
    /// complete, so layout tables with one real cell add nothing.
    private static let cellEnd: Character = "\u{1F}"
    private static let breaks: Set<String> = [
        "address", "article", "blockquote", "br", "center", "dd", "div", "dl", "dt", "footer",
        "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p",
        "pre", "section", "table", "tr", "ul",
    ]
    private static let invisible: Set<String> = ["head", "script", "style", "title"]

    /// The text around an open link, put back when the link closes.
    private struct OpenLink {
        let url: String
        let lines: [String]
        let line: String
        let bullet: String
    }

    private let bytes: [UInt8]
    private var index = 0
    private var lines: [String] = []
    private var line = ""
    private var bullet = ""
    private var link: OpenLink?
    private var linkedImages = 0
    /// Looked for once, so a page of stray head tags stays cheap.
    private var headNeverCloses = false

    private init(_ html: String) {
        bytes = Array(html.utf8)
    }

    // MARK: - Walking the markup

    private mutating func run(marker: (EmbeddedImage, String?) -> String) {
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<"), index + 1 < bytes.count {
                let next = bytes[index + 1]
                if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                    skipDeclaration()
                    continue
                }
                if next == UInt8(ascii: "/") || Self.isLetter(next) {
                    let tag = readTag()
                    apply(tag, marker: marker)
                    continue
                }
            }
            let start = index
            index += 1
            while index < bytes.count, bytes[index] != UInt8(ascii: "<") { index += 1 }
            append(Self.decodeEntities(String(decoding: bytes[start..<index], as: UTF8.self)))
        }
        closeLink()
        endLine()
    }

    private mutating func skipDeclaration() {
        let isComment = bytes[index...].starts(with: Array("<!--".utf8))
        let end = Array((isComment ? "-->" : ">").utf8)
        // A comment may close right away, as in the <!--> Outlook markup uses.
        index = position(of: end, from: index + 2).map { $0 + end.count } ?? bytes.count
    }

    private struct Tag {
        var name = ""
        var closes = false
        var attributes: [String: String] = [:]
    }

    private mutating func readTag() -> Tag {
        var tag = Tag()
        index += 1
        if bytes[index] == UInt8(ascii: "/") {
            tag.closes = true
            index += 1
        }
        tag.name = readWord(until: [UInt8(ascii: "/"), UInt8(ascii: ">")]).lowercased()
        while index < bytes.count, bytes[index] != UInt8(ascii: ">") {
            if Self.isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") {
                index += 1
                continue
            }
            let start = index
            let name = readWord(
                until: [UInt8(ascii: "="), UInt8(ascii: ">"), UInt8(ascii: "/")]
            ).lowercased()
            skipSpaces()
            var value = ""
            if index < bytes.count, bytes[index] == UInt8(ascii: "=") {
                index += 1
                skipSpaces()
                value = readValue()
            }
            if !name.isEmpty, tag.attributes[name] == nil {
                tag.attributes[name] = Self.decodeEntities(value)
            }
            if index == start { index += 1 }
        }
        index = min(index + 1, bytes.count)
        return tag
    }

    private mutating func readWord(until stops: Set<UInt8>) -> String {
        let start = index
        while index < bytes.count, !Self.isSpace(bytes[index]), !stops.contains(bytes[index]) {
            index += 1
        }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func readValue() -> String {
        guard index < bytes.count else { return "" }
        let quote = bytes[index]
        guard quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") else {
            return readWord(until: [UInt8(ascii: ">")])
        }
        index += 1
        let start = index
        while index < bytes.count, bytes[index] != quote { index += 1 }
        let value = String(decoding: bytes[start..<index], as: UTF8.self)
        index = min(index + 1, bytes.count)
        return value
    }

    private mutating func skipSpaces() {
        while index < bytes.count, Self.isSpace(bytes[index]) { index += 1 }
    }

    /// The next place needle appears, ignoring ASCII case.
    private func position(of needle: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= needle.count, start <= bytes.count - needle.count else { return nil }
        return (start...(bytes.count - needle.count)).first { offset in
            needle.indices.allSatisfy { Self.lowercased(bytes[offset + $0]) == needle[$0] }
        }
    }

    // MARK: - Tags

    private mutating func apply(_ tag: Tag, marker: (EmbeddedImage, String?) -> String) {
        if Self.invisible.contains(tag.name), !tag.closes {
            if tag.name == "head", headNeverCloses { return }
            if let end = position(of: Array("</\(tag.name)".utf8), from: index) {
                index = end
            } else if tag.name == "head" {
                headNeverCloses = true
            } else {
                index = bytes.count
            }
            return
        }
        switch tag.name {
        case "a":
            closeLink()
            if !tag.closes, let url = Self.linkAddress(tag.attributes["href"]) {
                link = OpenLink(url: url, lines: lines, line: line, bullet: bullet)
                lines = []
                line = ""
                bullet = ""
            }
        case "img":
            if !tag.closes { image(tag.attributes, marker: marker) }
        case "td", "th":
            if tag.closes { line.append(Self.cellEnd) }
        default:
            guard Self.breaks.contains(tag.name) else { return }
            endLine()
            if tag.name == "li" { bullet = tag.closes ? "" : "- " }
        }
    }

    private mutating func image(
        _ attributes: [String: String], marker: (EmbeddedImage, String?) -> String
    ) {
        let source = (attributes["src"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let description = Self.description(attributes["alt"])
        let scheme = source.prefix(while: { $0 != ":" }).lowercased()
        if scheme == "cid" {
            let id = String(source.dropFirst(4))
            line += marker(.contentID(id.removingPercentEncoding ?? id), description)
        } else if scheme == "data" {
            guard let data = Self.imageData(source) else { return }
            line += marker(.data(data), description)
        } else if let url = Self.serverAddress(source), !Self.isPixel(attributes) {
            line += "![\(description ?? "image")](\(url))"
            linkedImages += 1
        }
    }

    // MARK: - Text

    private mutating func append(_ text: String) {
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\u{200B}", "\u{FEFF}", "\u{034F}", "\u{AD}":
                continue
            case "\u{200C}" where line.isEmpty || line.last == " ":
                // Newsletters pad their preview text with these. Between
                // letters they are real spelling, so they stay there.
                continue
            case _ where scalar.properties.isWhitespace:
                if line.last != " " { line.append(" ") }
            case _ where Self.markup.contains(scalar), "(" where endsWithMarker:
                line.unicodeScalars.append("\\")
                line.unicodeScalars.append(scalar)
            default:
                line.unicodeScalars.append(scalar)
            }
        }
    }

    /// Whether the line ends with a bracket Honeycrisp wrote. A sender's "("
    /// right after it would turn an image marker into a link.
    private var endsWithMarker: Bool {
        let scalars = line.unicodeScalars
        return scalars.last == "]" && scalars.dropLast().last != "\\"
    }

    private mutating func endLine() {
        let cells = line.split(separator: Self.cellEnd)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        line = ""
        guard !cells.isEmpty else { return }
        lines.append(bullet + cells.joined(separator: " | "))
        bullet = ""
    }

    private mutating func closeLink() {
        guard let open = link else { return }
        link = nil
        let leads = lines.isEmpty && line.first == " "
        let trails = line.last == " "
        endLine()
        let inner = lines
        let text = inner.joined(separator: " ")
        lines = open.lines
        line = open.line
        bullet = open.bullet
        if leads, line.last != " " { line.append(" ") }
        if text.count > 500 {
            // A link that was never closed would swallow the message into
            // one line, so its text keeps its lines instead.
            endLine()
            lines += inner
            line = "(\(open.url))"
        } else if text == open.url {
            line += text
        } else if !text.isEmpty {
            // A "!" right before a link would make it read as an image.
            if line.unicodeScalars.last == "!" {
                line.unicodeScalars.removeLast()
                line += "\\!"
            }
            line += "[\(text)](\(open.url))"
        }
        if trails, line.last != " " { line.append(" ") }
    }

    // MARK: - Addresses

    private static func linkAddress(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = address.prefix(while: { $0 != ":" }).lowercased()
        guard ["http", "https", "mailto", "tel"].contains(scheme) else { return nil }
        return escaped(address: address)
    }

    private static func serverAddress(_ source: String) -> String? {
        if source.hasPrefix("//") { return escaped(address: "https:" + source) }
        let scheme = source.prefix(while: { $0 != ":" }).lowercased()
        return scheme == "http" || scheme == "https" ? escaped(address: source) : nil
    }

    /// Keeps an address from ending the markdown link early, or from holding
    /// something that reads as another one.
    private static func escaped(address: String) -> String {
        var result = ""
        for scalar in address.unicodeScalars where !CharacterSet.newlines.contains(scalar) {
            if scalar == " " || scalar == "(" || scalar == ")" || markup.contains(scalar) {
                result += "%" + String(scalar.value, radix: 16, uppercase: true)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func imageData(_ source: String) -> Data? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        let kind = source[..<comma].lowercased()
        guard kind.hasPrefix("data:image/"), kind.hasSuffix(";base64") else { return nil }
        let encoded = String(source[source.index(after: comma)...])
        return Data(
            base64Encoded: encoded.removingPercentEncoding ?? encoded,
            options: .ignoreUnknownCharacters)
    }

    /// Tracking pixels and spacers: hidden, or two pixels or less on a side.
    private static func isPixel(_ attributes: [String: String]) -> Bool {
        var sizes = [attributes["width"], attributes["height"]].compactMap { $0 }
        for declaration in (attributes["style"] ?? "").lowercased().split(separator: ";") {
            let pair = declaration.split(separator: ":", maxSplits: 1)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard pair.count == 2 else { continue }
            if pair[0] == "display", pair[1].hasPrefix("none") { return true }
            if pair[0] == "width" || pair[0] == "height" { sizes.append(pair[1]) }
        }
        return sizes.contains { size in
            let number = size.lowercased().replacingOccurrences(of: "px", with: "")
                .trimmingCharacters(in: .whitespaces)
            return Double(number).map { $0 <= 2 } ?? false
        }
    }

    // MARK: - Entities

    private static let entities: [String: String] = {
        // HTML names every character from U+00A0 to U+00FF, in this order.
        let latin = """
            nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg \
            plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 \
            iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml \
            Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave \
            Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil \
            egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc otilde \
            ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
            """
        var table = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
            "lsquo": "\u{2018}", "rsquo": "\u{2019}", "sbquo": "\u{201A}",
            "ldquo": "\u{201C}", "rdquo": "\u{201D}", "bdquo": "\u{201E}",
            "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}", "bull": "\u{2022}",
            "trade": "\u{2122}", "euro": "\u{20AC}", "larr": "\u{2190}", "rarr": "\u{2192}",
            "check": "\u{2713}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "ensp": " ", "emsp": " ",
            "thinsp": " ",
        ]
        for (offset, name) in latin.split(separator: " ").enumerated() {
            table[String(name)] = Unicode.Scalar(UInt32(0xA0 + offset)).map { String($0) }
        }
        return table
    }()

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            rest = rest[ampersand...]
            let name = rest.dropFirst().prefix(12).prefix(while: { $0 != ";" })
            let end = rest.index(rest.startIndex, offsetBy: name.count + 1)
            if end < rest.endIndex, rest[end] == ";", let value = entity(name) {
                result += value
                rest = rest[rest.index(after: end)...]
            } else {
                result.append("&")
                rest = rest.dropFirst()
            }
        }
        return result + rest
    }

    private static func entity(_ name: Substring) -> String? {
        guard name.first == "#" else { return entities[String(name)] }
        let digits = name.dropFirst()
        let code =
            digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        guard let code, code >= 32, let scalar = Unicode.Scalar(code) else { return nil }
        return String(scalar)
    }

    // MARK: - Bytes

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (0x09...0x0D).contains(byte)
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(lowercased(byte))
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
    }
}
