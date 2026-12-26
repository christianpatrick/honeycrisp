import Foundation
import Testing
import HoneycrispCore

/// Real chat.db reads, opt in because they need Full Disk Access on the
/// test host (Terminal): HONEYCRISP_INTEGRATION=1 swift test
@Suite(
    "Messages integration",
    .enabled(if: ProcessInfo.processInfo.environment["HONEYCRISP_INTEGRATION"] == "1"))
struct MessagesIntegrationTests {
    @Test("recent returns plausible conversations from the real database")
    func recent() async throws {
        let database = ChatDatabase()
        let conversations = try await database.recentConversations(limit: 5, since: nil, unreadOnly: false)
        #expect(!conversations.isEmpty)
        for conversation in conversations {
            #expect(!conversation.id.isEmpty)
            #expect(!conversation.lastMessage.isEmpty)
            #expect(conversation.lastAt.timeIntervalSinceReferenceDate > 0)
        }
    }

    @Test("search runs against the real database without error")
    func search() async throws {
        let database = ChatDatabase()
        _ = try await database.searchMessages(query: "the", contact: nil, since: nil, until: nil, limit: 5)
    }

    @Test("reactions read from the real database with a sender and an emoji")
    func reactions() async throws {
        let database = ChatDatabase()
        let messages = try await database.searchMessages(
            query: nil, contact: nil, since: Date(timeIntervalSinceNow: -90 * 86_400), until: nil,
            limit: 2000)
        let reactions = messages.flatMap(\.reactions)
        #expect(!reactions.isEmpty)
        for reaction in reactions {
            #expect(!reaction.sender.isEmpty)
            #expect(!reaction.emoji.isEmpty)
            #expect(reaction.at.timeIntervalSinceReferenceDate > 0)
        }
    }
}
