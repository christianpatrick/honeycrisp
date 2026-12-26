import Foundation
import Testing

@testable import HoneycrispCore

private func message(_ text: String) -> MimeMessage {
    MimeMessage(rfc822: Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8))
}

/// GH-24: MIME parsing that keeps image bytes and the order of the parts.
@Suite("MIME message")
struct MimeMessageTests {
    @Test("an alternative gives its HTML version, with related images numbered by position")
    func alternativeWithRelated() {
        let parsed = message(
            """
            Subject: Chart
            Content-Type: multipart/mixed; boundary="OUT"

            preamble
            --OUT
            Content-Type: multipart/alternative;
             boundary=ALT

            --ALT
            Content-Type: text/plain

            plain version
            --ALT
            Content-Type: multipart/related; boundary="REL"

            --REL
            Content-Type: text/html; charset=utf-8
            Content-Transfer-Encoding: quoted-printable

            <p>caf=C3=A9 =
            now</p><img src=3D"cid:c1">
            --REL
            Content-Type: image/png; name="chart.png"
            Content-Transfer-Encoding: base64
            Content-ID: <c1>

            AAEC
            AwQ=
            --REL--
            --ALT--
            --OUT
            Content-Type: application/pdf

            not text
            --OUT--
            """)
        #expect(
            parsed.segments == [
                .html("<p>caf\u{E9} now</p><img src=\"cid:c1\">"),
                .image(
                    MimeImage(
                        partNumber: "1.2.2", contentID: "c1", name: "chart.png",
                        data: Data([0, 1, 2, 3, 4]))),
            ])
    }

    @Test("an alternative with no HTML gives the plain text")
    func plainAlternative() {
        let parsed = message(
            """
            Content-Type: multipart/alternative; boundary=A

            --A
            Content-Type: text/plain

            only this
            --A
            Content-Type: text/calendar

            BEGIN:VCALENDAR
            --A--
            """)
        #expect(parsed.segments == [.plain("only this")])
    }

    @Test("a photo between two text parts keeps its place, and attached text is not body")
    func photoInTheMiddle() {
        let parsed = message(
            """
            Content-Type: multipart/mixed; boundary="M"

            --M
            Content-Type: text/plain

            above
            --M
            Content-Type: image/jpeg
            Content-Disposition: inline; filename="photo.jpg"
            Content-Transfer-Encoding: base64

            /9j/
            --M
            Content-Type: text/plain

            below
            --M
            Content-Type: text/plain; name="log.txt"
            Content-Disposition: attachment; filename="log.txt"

            noise
            --M--
            """)
        #expect(
            parsed.segments == [
                .plain("above"),
                .image(
                    MimeImage(
                        partNumber: "2", contentID: nil, name: "photo.jpg",
                        data: Data([0xFF, 0xD8, 0xFF]))),
                .plain("below"),
            ])
    }

    @Test("a message with no parts, and one with no content type, are their own text")
    func singlePart() {
        #expect(
            message("Content-Type: text/html\n\n<b>Hi</b>").segments == [.html("<b>Hi</b>")])
        #expect(message("Subject: x\n\nHello").segments == [.plain("Hello")])
    }

    @Test("an image part Mail split out has no data")
    func splitOutImage() {
        let parsed = message(
            """
            Content-Type: multipart/related; boundary=R

            --R
            Content-Type: text/html

            <img src="cid:a">
            --R
            Content-Type: image/png
            Content-ID: <a>
            Content-Transfer-Encoding: base64
            X-Apple-Content-Length: 5000


            --R--
            """)
        #expect(
            parsed.segments.last
                == .image(MimeImage(partNumber: "2", contentID: "a", name: nil, data: nil)))
    }

    @Test("a boundary only counts at the start of a line")
    func boundaryInText() {
        let parsed = message(
            """
            Content-Type: multipart/mixed; boundary=B

            --B
            Content-Type: text/plain

            see --B in here
            --Bother
            --B--
            """)
        #expect(parsed.segments == [.plain("see --B in here\n--Bother")])
    }
}
