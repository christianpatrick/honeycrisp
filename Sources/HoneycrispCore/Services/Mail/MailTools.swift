import Foundation
import MCP

/// Turns mail tool calls into MailServicing calls and service results into
/// JSON plus audit copy in the mock's voice.
public struct MailTools: Sendable {
    private let service: any MailServicing

    public init(service: any MailServicing) {
        self.service = service
    }

    public func execute(action: String, arguments: [String: Value], defaultLimit: Int)
        async throws -> ToolOutcome
    {
        switch action {
        case "search":
            return try await search(arguments, defaultLimit: defaultLimit)
        case "mailboxes":
            return try await mailboxes()
        case "read":
            return try await read(arguments, defaultLimit: defaultLimit)
        case "draft":
            return try await compose(arguments, send: false)
        case "send":
            return try await compose(arguments, send: true)
        case "mark_read":
            return try await markRead(arguments, defaultLimit: defaultLimit)
        case "update":
            return try await update(arguments, defaultLimit: defaultLimit)
        case "delete":
            return try await delete(arguments, defaultLimit: defaultLimit)
        default:
            throw ToolFailure("Mail cannot do \"\(action)\".")
        }
    }

    /// One message by message_id, or a whole conversation by thread_id.
    private func messageTargets(
        _ arguments: [String: Value], defaultLimit: Int, toolName: String
    ) async throws -> (ids: [String], what: String) {
        if let messageID = string(arguments["message_id"]), !messageID.isEmpty {
            return ([messageID], "the message")
        }
        if let threadID = string(arguments["thread_id"]), !threadID.isEmpty {
            let thread = try await service.indexedThread(
                id: threadID, limit: max(defaultLimit, 100))
            return (thread.messages.map(\.id), "the thread \u{201C}\(thread.subject)\u{201D}")
        }
        throw ToolFailure(
            "\(toolName) needs a message_id from mail_search, or a thread_id for the whole conversation."
        )
    }

    private func update(_ arguments: [String: Value], defaultLimit: Int) async throws
        -> ToolOutcome
    {
        let read = bool(arguments["read"])
        let flagged = bool(arguments["flagged"])
        guard read != nil || flagged != nil else {
            throw ToolFailure(
                "mail_update needs read or flagged: what to change on the message.")
        }
        let (ids, what) = try await messageTargets(
            arguments, defaultLimit: defaultLimit, toolName: "mail_update")
        let changed = try await service.setState(messageIDs: ids, read: read, flagged: flagged)
        var changes: [String] = []
        if let read { changes.append(read ? "read" : "unread") }
        if let flagged { changes.append(flagged ? "flagged" : "unflagged") }
        let state = changes.joined(separator: ", ")
        return ToolOutcome(
            content: try ToolJSON.encode(["updated": changed]),
            auditAction: "Updated \(what)",
            auditSummary:
                "Set \(state) on \(changed) message\(changed == 1 ? "" : "s"). Mail syncs the change to your mail server.",
            auditRows: [
                AuditDetailRow(label: "Changed", value: state),
                AuditDetailRow(
                    label: "Messages", value: "\(changed) message\(changed == 1 ? "" : "s")"),
            ]
        )
    }

    private func delete(_ arguments: [String: Value], defaultLimit: Int) async throws
        -> ToolOutcome
    {
        let (ids, what) = try await messageTargets(
            arguments, defaultLimit: defaultLimit, toolName: "mail_delete")
        let deleted = try await service.delete(messageIDs: ids)
        return ToolOutcome(
            content: try ToolJSON.encode(["deleted": deleted]),
            auditAction: "Deleted \(what)",
            auditSummary:
                "Moved \(deleted) message\(deleted == 1 ? "" : "s") to Mail's Trash. Mail syncs the change to your mail server.",
            auditRows: [
                AuditDetailRow(
                    label: "Deleted", value: "\(deleted) message\(deleted == 1 ? "" : "s")"),
                AuditDetailRow(label: "Where", value: "Mail's Trash"),
            ]
        )
    }

    private func markRead(_ arguments: [String: Value], defaultLimit: Int) async throws
        -> ToolOutcome
    {
        let messageID = string(arguments["message_id"])
        let threadID = string(arguments["thread_id"])
        let ids: [String]
        let what: String
        if let messageID, !messageID.isEmpty {
            ids = [messageID]
            what = "the message"
        } else if let threadID, !threadID.isEmpty {
            let thread = try await service.indexedThread(
                id: threadID, limit: max(defaultLimit, 100))
            ids = thread.messages.map(\.id)
            what = "the thread \u{201C}\(thread.subject)\u{201D}"
        } else {
            throw ToolFailure(
                "mail_mark_read needs a message_id from mail_search, or a thread_id to mark the whole conversation."
            )
        }
        let marked = try await service.markRead(messageIDs: ids)
        return ToolOutcome(
            content: try ToolJSON.encode(["marked": marked]),
            auditAction: "Marked \(what) as read",
            auditSummary:
                "Updated read status on \(marked) message\(marked == 1 ? "" : "s"). Mail syncs the change to your mail server.",
            auditRows: [
                AuditDetailRow(label: "Marked", value: "\(marked) message\(marked == 1 ? "" : "s")")
            ]
        )
    }

    private func search(_ arguments: [String: Value], defaultLimit: Int) async throws
        -> ToolOutcome
    {
        let query = string(arguments["query"]).flatMap { $0.isEmpty ? nil : $0 }
        let mailbox = string(arguments["mailbox"])
        let from = string(arguments["from"])
        let to = string(arguments["to"])
        let since = try dateArg(arguments, "since")
        let until = try dateArg(arguments, "until")
        let unreadOnly = bool(arguments["unread_only"]) ?? false
        let limit = int(arguments["limit"]) ?? defaultLimit
        let found = try await service.search(
            query: query, mailbox: mailbox, from: from, to: to,
            since: since, until: until, unreadOnly: unreadOnly, limit: limit)

        var rows = [AuditDetailRow(label: "Mailbox", value: mailbox ?? "All mailboxes")]
        if let query { rows.append(AuditDetailRow(label: "Query", value: query)) }
        if let from { rows.append(AuditDetailRow(label: "From", value: from)) }
        if let to { rows.append(AuditDetailRow(label: "To", value: to)) }
        if let since {
            rows.append(AuditDetailRow(label: "Since", value: ToolDates.rowString(since)))
        }
        if let until {
            rows.append(AuditDetailRow(label: "Until", value: ToolDates.rowString(until)))
        }
        if unreadOnly { rows.append(AuditDetailRow(label: "Filter", value: "Unread only")) }
        rows.append(AuditDetailRow(label: "Returned", value: "\(found.count) messages"))

        let auditAction =
            query.map { "Searched Mail for \u{201C}\($0)\u{201D}" }
            ?? (unreadOnly ? "Checked unread mail" : "Read the latest mail")
        return ToolOutcome(
            content: try ToolJSON.encode(found),
            auditAction: auditAction,
            auditSummary: "Read \(found.count) message summaries. Nothing was modified.",
            auditRows: rows
        )
    }

    private func mailboxes() async throws -> ToolOutcome {
        let names = try await service.mailboxes()
        return ToolOutcome(
            content: try ToolJSON.encode(names),
            auditAction: "Listed the mailboxes",
            auditSummary: "Read \(names.count) mailbox names. Nothing was modified.",
            auditRows: [AuditDetailRow(label: "Returned", value: "\(names.count) mailboxes")]
        )
    }

    private func read(_ arguments: [String: Value], defaultLimit: Int) async throws -> ToolOutcome
    {
        if let messageID = string(arguments["message_id"]), !messageID.isEmpty {
            return try await readFormatted(messageID)
        }
        guard let threadID = string(arguments["thread_id"]), !threadID.isEmpty else {
            throw ToolFailure(
                "mail_read needs a thread_id from mail_search, or a message_id for the formatted version of one email."
            )
        }
        let limit = int(arguments["limit"]) ?? defaultLimit
        let thread = try await service.thread(id: threadID, limit: limit)
        let with = thread.participants.prefix(3).joined(separator: ", ")
        let more = thread.participants.count > 3 ? ", +\(thread.participants.count - 3)" : ""
        var rows = [
            AuditDetailRow(label: "Thread", value: thread.subject),
            AuditDetailRow(label: "With", value: with + more),
            AuditDetailRow(
                label: "Returned", value: "Subject, \(thread.messages.count) message bodies"),
        ]
        // Mail downloading a body it lacked is the one side effect a read
        // can have (GH-12), so the activity list names it.
        let downloaded = thread.downloadedBodies
        let bodies = downloaded == 1 ? "body" : "bodies"
        var summary = "Returned the subject and \(thread.messages.count) message bodies."
        if downloaded > 0 {
            summary += " Mail downloaded \(downloaded) \(bodies) it did not have yet."
            rows.append(AuditDetailRow(label: "Downloaded", value: "\(downloaded) \(bodies)"))
        }
        return ToolOutcome(
            content: try ToolJSON.encode(thread),
            auditAction: "Read the thread \u{201C}\(thread.subject)\u{201D}",
            auditSummary: summary + " Nothing was modified.",
            auditRows: rows
        )
    }

    private func readFormatted(_ messageID: String) async throws -> ToolOutcome {
        let message = try await service.formattedMessage(id: messageID)
        let count = message.attachedImages.count
        let images = "\(count) image\(count == 1 ? "" : "s")"
        let linked = message.linkedImages
        var summary = "Returned the text and \(images)."
        var rows = [
            AuditDetailRow(label: "Subject", value: message.subject),
            AuditDetailRow(label: "From", value: message.fromName ?? message.from),
            AuditDetailRow(label: "Returned", value: "Formatted text, \(images)"),
        ]
        if linked > 0 {
            summary +=
                linked == 1
                ? " 1 image on a server stayed as a link and was not loaded."
                : " \(linked) images on a server stayed as links and were not loaded."
            rows.append(AuditDetailRow(label: "Not loaded", value: "\(linked) on a server"))
        }
        if message.downloaded {
            summary +=
                " Mail handed over the full message, because part of it was not on this Mac."
            rows.append(AuditDetailRow(label: "Downloaded", value: "The full message"))
        }
        return ToolOutcome(
            content: try ToolJSON.encode(message),
            auditAction: "Read the formatted version of \u{201C}\(message.subject)\u{201D}",
            auditSummary: summary + " Nothing was modified.",
            auditRows: rows,
            images: message.attachedImages
        )
    }

    private func compose(_ arguments: [String: Value], send: Bool) async throws -> ToolOutcome {
        let verb = send ? "send" : "draft"
        guard let body = string(arguments["body"]), !body.isEmpty else {
            throw ToolFailure("mail_\(verb) needs the body text.")
        }
        var to = stringArray(arguments["to"])
        var subject = string(arguments["subject"])
        var replyName: String?

        if let replyID = string(arguments["reply_to_message_id"]) {
            guard let original = try await service.messageSummary(id: replyID) else {
                throw ToolFailure("No message matched the id \u{201C}\(replyID)\u{201D}.")
            }
            replyName = original.fromName ?? original.from
            if to.isEmpty { to = [original.from] }
            if subject == nil {
                subject =
                    original.subject.lowercased().hasPrefix("re:")
                    ? original.subject : "Re: \(original.subject)"
            }
        }
        guard !to.isEmpty else {
            throw ToolFailure(
                "mail_\(verb) needs recipients: pass to addresses or a reply_to_message_id.")
        }
        let draft = MailDraft(to: to, cc: stringArray(arguments["cc"]), subject: subject, body: body)
        let receipt = send ? try await service.send(draft) : try await service.draft(draft)

        let who = replyName ?? to.joined(separator: ", ")
        var rows = [
            AuditDetailRow(label: "To", value: to.joined(separator: ", "))
        ]
        if let subject {
            rows.append(AuditDetailRow(label: "Subject", value: subject))
        }
        if send {
            rows.append(AuditDetailRow(label: "Sent", value: "Yes, after approval"))
            return ToolOutcome(
                content: try ToolJSON.encode(receipt),
                auditAction: "Sent a mail to \(who)",
                auditSummary: "The mail was sent after you approved it.",
                auditRows: rows
            )
        }
        rows.append(AuditDetailRow(label: "Saved", value: "Drafts mailbox"))
        return ToolOutcome(
            content: try ToolJSON.encode(receipt),
            auditAction: replyName.map { "Drafted a reply to \($0)" }
                ?? "Drafted a mail to \(who)",
            auditSummary: "Saved a draft in Mail. Nothing was sent.",
            auditRows: rows
        )
    }
}
