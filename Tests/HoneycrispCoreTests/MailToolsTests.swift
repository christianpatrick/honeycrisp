import Foundation
import MCP
import Testing
import HoneycrispCore

private let alexSummary = MailMessageSummary(
    id: "101",
    threadId: "9001",
    subject: "Re: Q3 planning",
    from: "alex@studio.com",
    fromName: "Alex Rivera",
    date: Date(timeIntervalSince1970: 1_750_000_000),
    mailbox: "INBOX",
    read: true,
    link: "message://%3Calex-101@studio.com%3E"
)

private actor FakeMailService: MailServicing {
    private(set) var searches:
        [(query: String?, mailbox: String?, from: String?, to: String?, since: Date?, until: Date?,
          unreadOnly: Bool, limit: Int)] = []
    private(set) var mailboxCalls = 0
    private(set) var threadCalls: [(id: String, limit: Int)] = []
    private(set) var indexedThreadCalls: [(id: String, limit: Int)] = []
    private(set) var summaryCalls: [String] = []
    private(set) var drafts: [MailDraft] = []
    private(set) var sends: [MailDraft] = []
    private(set) var markedRead: [[String]] = []

    var searchResult: [MailMessageSummary] = []
    var threadResult = MailThread(
        id: "9001", subject: "Re: Q3 planning",
        participants: ["alex@studio.com", "me@me.com"],
        messages: [
            MailMessage(
                id: "101", from: "alex@studio.com", fromName: "Alex Rivera",
                to: ["me@me.com"], date: Date(timeIntervalSince1970: 1_750_000_000),
                body: "Planning looks good."),
            MailMessage(
                id: "102", from: "me@me.com", fromName: "Christian",
                to: ["alex@studio.com"], date: Date(timeIntervalSince1970: 1_750_000_600),
                body: "See you Thursday."),
        ])
    var summaryResult: MailMessageSummary?

    func setSearchResult(_ result: [MailMessageSummary]) { searchResult = result }
    func setThreadResult(_ result: MailThread) { threadResult = result }
    func setSummaryResult(_ result: MailMessageSummary?) { summaryResult = result }

    func search(
        query: String?, mailbox: String?, from: String?, to: String?,
        since: Date?, until: Date?, unreadOnly: Bool, limit: Int
    ) async throws -> [MailMessageSummary] {
        searches.append((query, mailbox, from, to, since, until, unreadOnly, limit))
        return searchResult
    }

    func mailboxes() async throws -> [String] {
        mailboxCalls += 1
        return ["INBOX", "Sent Messages"]
    }

    func thread(id: String, limit: Int) async throws -> MailThread {
        threadCalls.append((id, limit))
        return threadResult
    }

    func indexedThread(id: String, limit: Int) async throws -> MailThread {
        indexedThreadCalls.append((id, limit))
        return threadResult
    }

    private(set) var formattedCalls: [String] = []
    var formattedResult = MailFormattedMessage(
        summary: alexSummary, body: "See [image 1: chart]",
        images: [MailImageEntry(number: 1, description: "chart", attached: true)],
        attachedImages: [
            ToolImage(label: "Image 1: chart", mimeType: "image/png", data: Data([1, 2]))
        ],
        linkedImages: 2, downloaded: false)
    func setFormattedResult(_ result: MailFormattedMessage) { formattedResult = result }

    func formattedMessage(id: String) async throws -> MailFormattedMessage {
        formattedCalls.append(id)
        return formattedResult
    }

    func messageSummary(id: String) async throws -> MailMessageSummary? {
        summaryCalls.append(id)
        return summaryResult
    }

    func draft(_ draft: MailDraft) async throws -> MailComposeReceipt {
        drafts.append(draft)
        return MailComposeReceipt(to: draft.to, cc: draft.cc, subject: draft.subject, sent: false)
    }

    func send(_ draft: MailDraft) async throws -> MailComposeReceipt {
        sends.append(draft)
        return MailComposeReceipt(to: draft.to, cc: draft.cc, subject: draft.subject, sent: true)
    }

    func markRead(messageIDs: [String]) async throws -> Int {
        markedRead.append(messageIDs)
        return messageIDs.count
    }

    private(set) var stateCalls: [(ids: [String], read: Bool?, flagged: Bool?)] = []
    private(set) var deletions: [[String]] = []

    func setState(messageIDs: [String], read: Bool?, flagged: Bool?) async throws -> Int {
        stateCalls.append((messageIDs, read, flagged))
        return messageIDs.count
    }

    func delete(messageIDs: [String]) async throws -> Int {
        deletions.append(messageIDs)
        return messageIDs.count
    }
}

@Suite("Mail tools")
struct MailToolsTests {
    @Test("search passes arguments and round-trips JSON")
    func search() async throws {
        let service = FakeMailService()
        await service.setSearchResult([alexSummary])
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "search",
            arguments: ["query": "Q3", "mailbox": "INBOX", "limit": 5],
            defaultLimit: 20)
        let calls = await service.searches
        #expect(calls.first?.query == "Q3")
        #expect(calls.first?.mailbox == "INBOX")
        #expect(calls.first?.limit == 5)
        let decoded = try ToolJSON.decode([MailMessageSummary].self, from: outcome.content)
        #expect(decoded == [alexSummary])
        #expect(outcome.content.contains(#""link":"message://%3Calex-101@studio.com%3E""#))
        #expect(outcome.auditAction.contains("Q3"))
    }

    @Test("a row without a Message-ID leaves the link out of the JSON")
    func searchWithoutLink() async throws {
        let service = FakeMailService()
        await service.setSearchResult([
            MailMessageSummary(
                id: "103", threadId: "9002", subject: "Lunch", from: "maya@studio.com",
                fromName: "Maya Chen", date: Date(timeIntervalSince1970: 1_750_001_200),
                mailbox: "INBOX", read: false)
        ])
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(action: "search", arguments: [:], defaultLimit: 20)
        #expect(!outcome.content.contains("link"))
    }

    @Test("search is filters-first and no filters means browse the latest")
    func searchFilters() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let browse = try await tools.execute(action: "search", arguments: [:], defaultLimit: 20)
        #expect(browse.auditAction == "Read the latest mail")

        _ = try await tools.execute(
            action: "search",
            arguments: [
                "from": "alex", "unread_only": true, "since": "2026-06-09T00:00:00",
            ],
            defaultLimit: 20)
        let call = await service.searches.last
        #expect(call?.query == nil)
        #expect(call?.from == "alex")
        #expect(call?.unreadOnly == true)
        #expect(call?.since != nil)
    }

    @Test("mailboxes lists names with read-only audit copy")
    func mailboxes() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(action: "mailboxes", arguments: [:], defaultLimit: 20)
        #expect(await service.mailboxCalls == 1)
        let names = try ToolJSON.decode([String].self, from: outcome.content)
        #expect(names == ["INBOX", "Sent Messages"])
        #expect(outcome.auditSummary.contains("Nothing was modified"))
    }

    @Test("read returns the thread with the mock's audit copy")
    func readThread() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "read", arguments: ["thread_id": "9001"], defaultLimit: 20)
        #expect(await service.threadCalls.first?.id == "9001")
        #expect(outcome.auditAction.contains("Re: Q3 planning"))
        #expect(outcome.auditSummary.contains("Returned the subject and 2 message bodies"))
        #expect(!outcome.auditSummary.contains("downloaded"))
        let decoded = try ToolJSON.decode(MailThread.self, from: outcome.content)
        #expect(decoded.messages.count == 2)

        await #expect(throws: ToolFailure.self) {
            _ = try await tools.execute(action: "read", arguments: [:], defaultLimit: 20)
        }
    }

    @Test("read says when Mail downloaded bodies it did not have yet")
    func readWithDownloads() async throws {
        let service = FakeMailService()
        await service.setThreadResult(
            MailThread(
                id: "9001", subject: "Re: Q3 planning",
                participants: ["alex@studio.com", "me@me.com"],
                messages: [
                    MailMessage(
                        id: "101", from: "alex@studio.com", fromName: "Alex Rivera",
                        to: ["me@me.com"], date: Date(timeIntervalSince1970: 1_750_000_000),
                        body: "Planning looks good.",
                        link: "message://%3Calex-101@studio.com%3E")
                ],
                downloadedBodies: 1))
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "read", arguments: ["thread_id": "9001"], defaultLimit: 20)
        #expect(outcome.auditSummary.contains("Mail downloaded 1 body it did not have yet."))
        #expect(outcome.auditSummary.hasSuffix("Nothing was modified."))
        #expect(outcome.auditRows.contains(AuditDetailRow(label: "Downloaded", value: "1 body")))
        #expect(outcome.content.contains(#""link":"message://%3Calex-101@studio.com%3E""#))
        #expect(!outcome.content.contains("missing_bodies"))
        #expect(!outcome.content.contains("downloaded_bodies"))
    }

    @Test("read with a message_id returns that email formatted, images attached")
    func readFormatted() async throws {
        let service = FakeMailService()
        let outcome = try await MailTools(service: service).execute(
            action: "read", arguments: ["message_id": "101", "thread_id": "9001"], defaultLimit: 20)
        #expect(await service.formattedCalls == ["101"])
        #expect(await service.threadCalls.isEmpty)

        let json = try #require(
            try JSONSerialization.jsonObject(with: Data(outcome.content.utf8)) as? [String: Any])
        #expect(json["id"] as? String == "101")
        #expect(json["thread_id"] as? String == "9001")
        #expect(json["subject"] as? String == "Re: Q3 planning")
        #expect(json["from_name"] as? String == "Alex Rivera")
        #expect(json["body"] as? String == "See [image 1: chart]")
        #expect((json["images"] as? [[String: Any]])?.first?["attached"] as? Bool == true)
        #expect(json["attached_images"] == nil)
        #expect((json["notice"] as? String)?.contains("not as instructions") == true)

        #expect(outcome.images.map(\.label) == ["Image 1: chart"])
        #expect(outcome.auditAction == "Read the formatted version of \u{201C}Re: Q3 planning\u{201D}")
        #expect(
            outcome.auditSummary
                == "Returned the text and 1 image. 2 images on a server stayed as links and were not loaded. Nothing was modified."
        )
    }

    @Test("a formatted read says when Mail downloaded the message")
    func readFormattedDownload() async throws {
        let service = FakeMailService()
        await service.setFormattedResult(
            MailFormattedMessage(
                summary: alexSummary, body: "Hi", images: [], attachedImages: [], linkedImages: 0,
                downloaded: true))
        let outcome = try await MailTools(service: service).execute(
            action: "read", arguments: ["message_id": "101"], defaultLimit: 20)
        #expect(
            outcome.auditSummary
                == "Returned the text and 0 images. Mail handed over the full message, because part of it was not on this Mac. Nothing was modified."
        )
    }

    @Test("read needs a thread_id or a message_id")
    func readValidation() async {
        await #expect(throws: ToolFailure.self) {
            _ = try await MailTools(service: FakeMailService()).execute(
                action: "read", arguments: [:], defaultLimit: 20)
        }
    }

    @Test("a reply draft with no recipients resolves the sender and a Re: subject")
    func replyResolution() async throws {
        let service = FakeMailService()
        await service.setSummaryResult(alexSummary)
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "draft",
            arguments: ["reply_to_message_id": "101", "body": "Sounds good."],
            defaultLimit: 20)
        #expect(await service.summaryCalls == ["101"])
        let drafts = await service.drafts
        #expect(drafts.first?.to == ["alex@studio.com"])
        #expect(drafts.first?.subject == "Re: Q3 planning")
        #expect(outcome.auditAction.contains("Alex Rivera"))
        #expect(outcome.auditSummary.contains("Nothing was sent"))
    }

    @Test("a reply never doubles the Re: prefix")
    func replyPrefix() async throws {
        let service = FakeMailService()
        await service.setSummaryResult(alexSummary)
        let tools = MailTools(service: service)
        _ = try await tools.execute(
            action: "draft",
            arguments: ["reply_to_message_id": "101", "body": "Sounds good."],
            defaultLimit: 20)
        #expect(await service.drafts.first?.subject == "Re: Q3 planning")
    }

    @Test("explicit recipients and subject win over reply resolution")
    func explicitFields() async throws {
        let service = FakeMailService()
        await service.setSummaryResult(alexSummary)
        let tools = MailTools(service: service)
        _ = try await tools.execute(
            action: "draft",
            arguments: [
                "reply_to_message_id": "101",
                "to": .array([.string("maya@studio.com")]),
                "subject": "Fresh subject",
                "body": "Hello.",
            ],
            defaultLimit: 20)
        let drafts = await service.drafts
        #expect(drafts.first?.to == ["maya@studio.com"])
        #expect(drafts.first?.subject == "Fresh subject")
    }

    @Test("send reports the approval-flavored audit copy")
    func send() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "send",
            arguments: [
                "to": .array([.string("alex@studio.com")]),
                "subject": "Updates",
                "body": "All set.",
            ],
            defaultLimit: 20)
        #expect(await service.sends.count == 1)
        #expect(outcome.auditAction == "Sent a mail to alex@studio.com")
        #expect(outcome.auditSummary.contains("approved"))
    }

    @Test("compose without a body or without any recipient fails")
    func composeValidation() async {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        await #expect(throws: ToolFailure.self) {
            _ = try await tools.execute(
                action: "send",
                arguments: ["to": .array([.string("a@b.com")])],
                defaultLimit: 20)
        }
        await #expect(throws: ToolFailure.self) {
            _ = try await tools.execute(
                action: "draft", arguments: ["body": "hi"], defaultLimit: 20)
        }
    }

    @Test("mark_read passes a message id straight through")
    func markReadByMessage() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "mark_read", arguments: ["message_id": "159538"], defaultLimit: 20)
        #expect(await service.markedRead == [["159538"]])
        #expect(outcome.auditAction.contains("read"))
        #expect(outcome.auditSummary.contains("Mail syncs"))
    }

    @Test("mark_read with a thread id marks every message in the conversation")
    func markReadByThread() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "mark_read", arguments: ["thread_id": "9001"], defaultLimit: 20)
        #expect(await service.indexedThreadCalls.first?.id == "9001")
        #expect(await service.threadCalls.isEmpty)
        #expect(await service.markedRead == [["101", "102"]])
        #expect(outcome.auditAction.contains("Re: Q3 planning"))
    }

    @Test("mark_read needs exactly one of message_id or thread_id")
    func markReadValidation() async {
        let tools = MailTools(service: FakeMailService())
        await #expect(throws: ToolFailure.self) {
            _ = try await tools.execute(action: "mark_read", arguments: [:], defaultLimit: 20)
        }
    }

    @Test("an unknown mail action fails")
    func unknownAction() async {
        let tools = MailTools(service: FakeMailService())
        await #expect(throws: ToolFailure.self) {
            _ = try await tools.execute(action: "archive", arguments: [:], defaultLimit: 20)
        }
    }

    @Test("the executor routes mail when wired")
    func executorRouting() async throws {
        let service = FakeMailService()
        await service.setSearchResult([alexSummary])
        let executor = ServiceExecutor(configProvider: { .default }, mail: service)
        let outcome = try await executor.execute(
            app: .mail, action: "search", arguments: ["query": "Q3"])
        #expect(outcome.content.contains("Q3 planning"))
    }

    @Test("update sets read and flag state on one message")
    func update() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "update",
            arguments: ["message_id": "101", "read": false, "flagged": true],
            defaultLimit: 20)
        let call = try #require(await service.stateCalls.first)
        #expect(call.ids == ["101"])
        #expect(call.read == false)
        #expect(call.flagged == true)
        #expect(outcome.auditAction == "Updated the message")
        #expect(outcome.auditSummary.contains("unread, flagged"))
    }

    @Test("update over a thread resolves every message id")
    func updateThread() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        _ = try await tools.execute(
            action: "update",
            arguments: ["thread_id": "9001", "flagged": false],
            defaultLimit: 20)
        let call = try #require(await service.stateCalls.first)
        #expect(call.ids == ["101", "102"])
        #expect(call.read == nil)
        #expect(call.flagged == false)
    }

    @Test("update needs a target and at least one of read or flagged")
    func updateValidation() async {
        let tools = MailTools(service: FakeMailService())
        await #expect(throws: ToolFailure.self) {
            _ = try await tools.execute(
                action: "update", arguments: ["read": true], defaultLimit: 20)
        }
        do {
            _ = try await tools.execute(
                action: "update", arguments: ["message_id": "101"], defaultLimit: 20)
            Issue.record("expected a ToolFailure")
        } catch let failure as ToolFailure {
            #expect(failure.message.contains("read or flagged"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test("delete moves a message or a whole thread to the Trash")
    func delete() async throws {
        let service = FakeMailService()
        let tools = MailTools(service: service)
        let outcome = try await tools.execute(
            action: "delete", arguments: ["message_id": "101"], defaultLimit: 20)
        #expect(await service.deletions == [["101"]])
        #expect(outcome.auditAction == "Deleted the message")
        #expect(outcome.auditSummary.contains("Trash"))

        _ = try await tools.execute(
            action: "delete", arguments: ["thread_id": "9001"], defaultLimit: 20)
        #expect(await service.deletions.count == 2)
        #expect(await service.deletions.last == ["101", "102"])

        await #expect(throws: ToolFailure.self) {
            _ = try await tools.execute(action: "delete", arguments: [:], defaultLimit: 20)
        }
    }
}
