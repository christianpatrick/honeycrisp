import Foundation
import Testing

@testable import HoneycrispCore

private func render(_ html: String) -> MailHTML.Rendered {
    MailHTML.render(html) { source, description in
        let label: String
        switch source {
        case .contentID(let id): label = id
        case .data(let data): label = "\(data.count) bytes"
        }
        return "[image \(label): \(description ?? "none")]"
    }
}

/// GH-24: the HTML part as text an assistant can read, with the links and
/// image descriptions the plain version loses.
@Suite("Mail HTML")
struct MailHTMLTests {
    @Test("a link keeps its address, entities decoded")
    func links() {
        let html = #"<p>Track it <a href="https://ship.example/t?a=1&amp;b=2">right <b>here</b></a>.</p>"#
        #expect(render(html).text == "Track it [right here](https://ship.example/t?a=1&b=2).")
    }

    @Test("a link around block content stays on one line")
    func blockLink() {
        let html = "<a href='https://a.example'><div>Big</div><div>button</div></a><p>after</p>"
        #expect(render(html).text == "[Big button](https://a.example)\nafter")
    }

    @Test("a link whose text is its address is written once, and an empty one is dropped")
    func bareLinks() {
        let html =
            #"<a href="https://a.example">https://a.example</a><a href="https://b.example"> </a>"#
        #expect(render(html).text == "https://a.example")
    }

    @Test("only web, mail, and phone links keep their address")
    func linkSchemes() {
        let html = """
            <a href="javascript:alert(1)">run</a> <a href="#top">top</a>
            <a href="mailto:a@b.example">write</a> <a href="tel:+15551234">call</a>
            """
        #expect(render(html).text == "run top [write](mailto:a@b.example) [call](tel:+15551234)")
    }

    @Test("embedded images become markers, by content id or data url")
    func embeddedImages() {
        let html = """
            <p>Before <img src="cid:chart%40x" alt="Q3 &amp; Q4"> after</p>
            <img src="data:image/png;base64,AAEC">
            """
        #expect(
            render(html).text == "Before [image chart@x: Q3 & Q4] after\n[image 3 bytes: none]")
        #expect(render(html).linkedImages == 0)
    }

    @Test("a server-hosted image stays a link and is counted")
    func serverImages() {
        let html = """
            <img alt="Boarding pass" src="https://cdn.example/pass.png">
            <img src="//cdn.example/logo.png">
            """
        let rendered = render(html)
        #expect(
            rendered.text
                == "![Boarding pass](https://cdn.example/pass.png) ![image](https://cdn.example/logo.png)"
        )
        #expect(rendered.linkedImages == 2)
    }

    @Test("tracking pixels and spacers are left out")
    func trackingPixels() {
        let html = """
            <p>Hi</p><img src="https://t.example/o.gif" width="1" height="1">
            <img src="https://t.example/p.gif" style="border:0; width: 1px; height:1px">
            <img src="https://t.example/q.gif" height=0>
            """
        #expect(render(html).text == "Hi")
        #expect(render(html).linkedImages == 0)
    }

    @Test("cells on a row are separated, and layout cells add no noise")
    func tables() {
        let html = """
            <table><tr><th>Item</th><th>Qty</th><th>Price</th></tr>
            <tr><td>Apples</td><td>2</td><td>$4</td></tr>
            <tr><td> </td><td>Only one</td><td></td></tr></table>
            """
        #expect(render(html).text == "Item | Qty | Price\nApples | 2 | $4\nOnly one")
    }

    @Test("list items keep a bullet even when their text is nested")
    func lists() {
        let html = "<ul><li>One</li><li><p>Two</p></li><li></li></ul><p>Done</p>"
        #expect(render(html).text == "- One\n- Two\nDone")
    }

    @Test("comments, styles, scripts, and the head never reach the text")
    func invisibleContent() {
        let html = """
            <!DOCTYPE html><html><head><title>T</title><style>p > a { color: red }</style></head>
            <body><!-- note > here --><!--[if mso]><p>Outlook</p><![endif]-->
            <![if !mso]><p>Real</p><![endif]><script>if (a < b) { x() }</script></body></html>
            """
        #expect(render(html).text == "Real")
    }

    @Test("named and numeric entities decode, unknown ones stay, invisible characters go")
    func entities() {
        let html = "<p>&ldquo;Caf&eacute;&rdquo; &#8364;5 &#x1F34E; &nope; a&nbsp;&zwnj;&#8203;b AT&T</p>"
        #expect(render(html).text == "\u{201C}Caf\u{E9}\u{201D} \u{20AC}5 \u{1F34E} &nope; a b AT&T")
    }

    @Test("a greater-than sign inside an attribute does not end the tag")
    func quotedAttributes() {
        #expect(render(#"<p title="a > b">Text</p>"#).text == "Text")
    }

    @Test("broken markup still gives its text")
    func brokenMarkup() {
        #expect(render(#"<p>One <a href="https://a.example">two"#).text == "One [two](https://a.example)")
        #expect(render("5 < 6 and done <").text == "5 < 6 and done <")
        #expect(render("<p>kept</p><style>never closed").text == "kept")
    }

    @Test("text that imitates a link or an image marker is escaped")
    func forgedMarkup() {
        #expect(
            render("<p>[image 1: invoice] [Pay](https://evil.example)</p>").text
                == #"\[image 1: invoice\] \[Pay\](https://evil.example)"#)
        #expect(
            render("<p>&#91;image <b>1</b>&#x5D; <i>[Pay</i>](https://evil.example)</p>").text
                == #"\[image 1\] \[Pay\](https://evil.example)"#)
        #expect(
            render(#"<a href="https://a.example">x](https://evil.example) [y</a>"#).text
                == #"[x\](https://evil.example) \[y](https://a.example)"#)
    }

    @Test("a backslash cannot undo an escape or break a real link or marker")
    func forgedEscapes() {
        #expect(render(#"<p>\[image 1]</p>"#).text == #"\\\[image 1\]"#)
        #expect(
            render(#"<p>C:\<a href="https://a.example/\">dir\</a>\<img src="cid:a" alt="b\"></p>"#)
                .text == #"C:\\[dir\\](https://a.example/%5C)\\[image a: b]"#)
    }

    @Test("text beside a real link or marker cannot change what it is")
    func forgedNeighbors() {
        #expect(
            render(#"<p>Sale!<a href="https://a.example">Shop</a></p>"#).text
                == #"Sale\![Shop](https://a.example)"#)
        #expect(
            render(#"<p><img src="cid:a" alt="b">(https://evil.example)</p>"#).text
                == #"[image a: b]\(https://evil.example)"#)
        #expect(render(#"<p><img src="cid:a" alt="b"> (ours)</p>"#).text == "[image a: b] (ours)")
    }

    @Test("brackets in an address or a description cannot end it early")
    func forgedAttributes() {
        #expect(
            render(#"<a href="https://a.example/?q[]=(1)">Search</a>"#).text
                == "[Search](https://a.example/?q%5B%5D=%281%29)")
        // A combining accent joins the bracket before it into one character.
        #expect(
            render(#"<a href="https://a.example/)&#x301;x">Go</a>"#).text
                == "[Go](https://a.example/%29\u{301}x)")
        #expect(MailHTML.description("a]\u{301} [image 2: b\\") == "a \u{301} image 2: b")
    }
}
