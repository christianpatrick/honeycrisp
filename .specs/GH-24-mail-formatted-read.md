# GH-24: Read the formatted version of an email

## Why

mail_read returns the plain text part of an email whenever there is one. Some senders put less in that part than in the HTML part, so an agent misses things I can see when I open the same email in Mail. When mail_read does fall back to HTML, it drops link addresses, image descriptions, and the images themselves.

## Scope

- mail_read takes a `message_id`. With one, it returns the formatted version of that single email: the HTML part as readable text with its links and image descriptions, plus the images that came inside the email as MCP image content.
- Images hosted on a server stay as links. Honeycrisp never loads them.
- Tool results can carry images, on both the stdio and HTTP transports.

## Out of scope

- Loading server-hosted images. It can tell the sender the email was opened, and it would break the rule that the only outbound request is the update check.
- Rendering the email as a picture.
- Formatted versions of a whole thread in one call. Client limits on result size make one email at a time the safe unit.
- Attachments that are not images, and formatted drafts or sends.
- Changing what mail_read returns for a `thread_id`.

## Design

### The tool

- `mail_read` accepts `thread_id` or `message_id`. `thread_id` behaves as it did. `message_id` wins when both are present, and neither is an error. The schema stops requiring `thread_id`, because either one is enough.
- Anyone can send an email, and the text may try to give the agent orders. The notice says the content came from the sender and is not instructions, and the tool description says the same for both kinds of read. This lowers the risk and does not remove it: the permission switches and the approval before a send are the real limits.
- No new tool and no catalog change. It rides mail.read.
- The JSON holds id, threadId, subject, from, fromName, date, mailbox, link, body, images, and a notice. Each entry in images has a number, a description or file name when there is one, whether it is attached to the result, and a note when it is not.
- The body marks where each embedded image sat with `[image 1: description]`. A link reads `[text](url)`, and a server-hosted image reads `![description](url)`.
- A sender cannot type those forms. `[`, `]`, and `\` in the sender's own text come back with a backslash in front, in HTML and plain text parts alike, so a bracket with no backslash is always one Honeycrisp wrote. A `!` right before a link, and a `(` right after an image marker, are escaped for the same reason. Descriptions drop those characters, and addresses percent-encode them.

### Reading the message

- MailDatabase gains source(forMessageID:), which finds the .emlx the way thread does and returns the raw RFC822 bytes plus the folder where Mail keeps parts it split out of a .partial.emlx: `Attachments/<message id>/<part number>/<file>`, beside `Messages`. The part number follows the MIME position, like 2 or 1.2. That layout comes from public notes on the format, not from Apple, so it is only the first place to look.
- When there is no source on disk, or an embedded image is in neither place, MailService asks Mail for the source through the GH-12 fetcher. This is the same Apple event read, and AGENTS.md says so. An image Mail does not hand over is listed as not on this Mac, and the text still comes back.
- MimeMessage parses bytes instead of strings, so image data survives. In multipart/alternative it takes the HTML version and falls back to plain text. In other multiparts it keeps text and image parts in order, which is how Mail writes an email with a photo in the middle. A text part marked as an attachment is not body text.
- MailHTML turns the HTML into text. It drops comments, style, script, and head, keeps list bullets, puts ` | ` between table cells on a row, and decodes named and numeric entities. It leaves out server-hosted images of two pixels or less on a side, because those are tracking pixels and spacers. Only http, https, mailto, and tel links keep their address.

### Images

- An image counts as embedded when it is an image part of the message, whether or not the HTML refers to it, or a data: URL in the HTML. One the HTML never mentions keeps its place among the message parts. Numbers follow reading order.
- Some MCP clients cap a tool result at about 150,000 characters, and base64 may count toward it. The whole result stays under 140,000: the body is cut at 60,000 characters with a sentence saying so, and the images share what is left, at most six, largest first when there are more. They come back in reading order.
- MailImageFitting is the seam that makes an image fit a byte count. ImageIOFitter passes a small PNG, JPEG, GIF, or WebP through and otherwise draws a smaller JPEG on white. It reads the bytes it is handed and nothing else.
- ImageIOFitter decodes only PNG, JPEG, GIF, WebP, and HEIC or HEIF. Anyone can send an email, and macOS has decoders for many rare formats, so anything else is refused before it is decoded. The image is listed with a note and the text still comes back.
- ToolOutcome and GatewayResult carry images. Both transports build CallTool.Result in one shared place: the JSON text first, then each image after a short text label. A result with images sends no structuredContent, because some clients show only structuredContent when it is there, and the images would be lost.

### Audit

- The activity list says "Read the formatted version of ..." with the number of images returned and how many server-hosted images were left as links. It says when Mail downloaded the message.

## Test plan

Failing tests first:

- MailHTMLTests: links, image markers, server-hosted images, tracking pixels, tables, lists, entities, comments, and unsafe link schemes, and text that imitates a link or an image marker.
- MimeMessageTests: alternative, related, and mixed layouts, transfer encodings, image parts with their part numbers, attached text left out, and split parts read from a folder.
- MailDatabaseTests: source for .emlx and .partial.emlx, the Attachments folder, and an unknown id.
- MailServiceTests with fakes: embedded images come back in order, a missing image or body asks Mail once, a complete message never asks, the size limits hold, and an email with nothing to read fails with a sentence.
- MailToolsTests: message_id routing, the JSON with its notice, the audit copy, and the error when both ids are missing.
- ToolGatewayTests and MCPHTTPRouterTests: images reach the MCP result, and structuredContent is left out only then.
- ImageIOFitterTests, on a Mac: a small image passes through untouched, a big one shrinks under its limit, and bytes that are not an image give nil. A real TIFF, BMP, or PDF gives nil too, and a HEIC photo becomes a JPEG.
- Integration, gated behind HONEYCRISP_INTEGRATION=1: recent real messages return a formatted version.
- Live: read an email with an embedded image from the MCP clients I use, and confirm the agent can describe the image. Some clients are reported to drop images from tool results.

## Acceptance criteria

- `swift build` and `swift test` pass on a Mac.
- mail_read with a `message_id` returns link addresses and embedded images that the thread read leaves out.
- Nothing in the read path makes a network request. Server-hosted images come back as links only.
- mail_read with a `thread_id` returns what it did before.
- The catalog stays at thirty-three actions and the approval set is unchanged.
