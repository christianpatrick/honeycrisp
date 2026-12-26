import Foundation

/// An image part of an email. data is nil when Mail split the bytes out of
/// the message file, or never downloaded them.
struct MimeImage: Equatable {
    /// The MIME position, like 2 or 1.2, which is also how Mail names the
    /// folder a split-out part goes in.
    let partNumber: String
    let contentID: String?
    let name: String?
    let data: Data?
}

/// The readable parts of an email in order (GH-24). MimeText answers with
/// one plain string; this works on bytes, so image data survives, and it
/// picks the HTML version of an alternative.
struct MimeMessage {
    enum Segment: Equatable {
        case html(String)
        case plain(String)
        case image(MimeImage)
    }

    let segments: [Segment]

    init(rfc822: Data) {
        segments = Self.segments(of: Array(rfc822)[...], number: "", depth: 0)
    }

    private static func segments(of part: ArraySlice<UInt8>, number: String, depth: Int)
        -> [Segment]
    {
        let (headers, body) = split(part)
        let type = headers["content-type"] ?? "text/plain"
        let kind = type.lowercased()

        if kind.hasPrefix("multipart/") {
            guard depth < 20, let boundary = MimeText.parameter("boundary", in: type) else {
                return []
            }
            let children = parts(of: body, boundary: boundary).enumerated().map { offset, child in
                segments(
                    of: child, number: number.isEmpty ? "\(offset + 1)" : "\(number).\(offset + 1)",
                    depth: depth + 1)
            }
            guard kind.hasPrefix("multipart/alternative") else { return children.flatMap { $0 } }
            // Senders list alternatives from plainest to richest.
            return children.last { $0.contains(where: \.isHTML) }
                ?? children.last { !$0.isEmpty } ?? []
        }

        let encoding = headers["content-transfer-encoding"] ?? ""
        let disposition = headers["content-disposition"] ?? ""
        if kind.hasPrefix("image/") {
            let data = decode(body, encoding: encoding)
            let name =
                MimeText.parameter("filename", in: disposition)
                ?? MimeText.parameter("name", in: type)
            return [
                .image(
                    MimeImage(
                        partNumber: number.isEmpty ? "1" : number,
                        contentID: headers["content-id"]?
                            .trimmingCharacters(in: CharacterSet(charactersIn: " <>")),
                        // An encoded name (RFC 2047) says nothing readable.
                        name: name.flatMap { $0.hasPrefix("=?") ? nil : $0 },
                        data: data.isEmpty ? nil : data))
            ]
        }
        guard !disposition.lowercased().hasPrefix("attachment") else { return [] }
        let isHTML = kind.hasPrefix("text/html")
        guard isHTML || kind.hasPrefix("text/plain") else { return [] }
        let text = MimeText.decodeCharset(decode(body, encoding: encoding))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        return [isHTML ? .html(text) : .plain(text)]
    }

    // MARK: - Bytes

    private static let newline = UInt8(ascii: "\n")
    private static let carriageReturn = UInt8(ascii: "\r")

    /// The headers and the body after the first blank line. A part with no
    /// blank line is all headers when it starts like one, which is what is
    /// left of a part whose body Mail split out.
    private static func split(_ part: ArraySlice<UInt8>) -> ([String: String], ArraySlice<UInt8>) {
        var start = part.startIndex
        while start < part.endIndex {
            let end = part[start...].firstIndex(of: newline) ?? part.endIndex
            let line = part[start..<end]
            let next = min(end + 1, part.endIndex)
            if line.isEmpty || line.elementsEqual([carriageReturn]) {
                return (headers(part[..<start]), part[next...])
            }
            if start == part.startIndex, !line.contains(UInt8(ascii: ":")) { return ([:], part) }
            start = next
        }
        return (headers(part), [])
    }

    private static func headers(_ bytes: ArraySlice<UInt8>) -> [String: String] {
        MimeText.headers(
            in: MimeText.decodeCharset(Data(bytes)).replacingOccurrences(of: "\r\n", with: "\n"))
    }

    /// The parts between boundary lines. The line break before a boundary
    /// belongs to the boundary.
    private static func parts(of body: ArraySlice<UInt8>, boundary: String) -> [ArraySlice<UInt8>] {
        let delimiter = Array("--\(boundary)".utf8)
        var found: [ArraySlice<UInt8>] = []
        var partStart: Int?
        var start = body.startIndex
        while start < body.endIndex {
            let end = body[start...].firstIndex(of: newline) ?? body.endIndex
            let next = min(end + 1, body.endIndex)
            if body[start..<end].starts(with: delimiter) {
                let tail = String(decoding: body[(start + delimiter.count)..<end], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if tail.isEmpty || tail == "--" {
                    if let partStart { found.append(trimmingBreak(body[partStart..<start])) }
                    partStart = next
                    if tail == "--" { return found }
                }
            }
            start = next
        }
        // A message cut short still gives its last part.
        if let partStart, partStart < body.endIndex { found.append(body[partStart...]) }
        return found
    }

    private static func trimmingBreak(_ part: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var part = part
        if part.last == newline { part.removeLast() }
        if part.last == carriageReturn { part.removeLast() }
        return part
    }

    private static func decode(_ body: ArraySlice<UInt8>, encoding: String) -> Data {
        switch encoding.lowercased().trimmingCharacters(in: .whitespaces) {
        case "base64":
            return Data(base64Encoded: Data(body), options: .ignoreUnknownCharacters) ?? Data()
        case "quoted-printable":
            return MimeText.quotedPrintableData(Array(body.filter { $0 != carriageReturn }))
        default:
            return Data(body)
        }
    }
}

extension MimeMessage.Segment {
    fileprivate var isHTML: Bool {
        if case .html = self { return true }
        return false
    }
}
