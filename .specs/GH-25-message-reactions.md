# GH-25: Messages shows reactions

## Why

Issue #25: reading a conversation leaves out reactions. If I heart a text instead of typing something back, an agent thinks I never answered. Every Messages query skips reaction rows (HC-008), which keeps "Loved an image" out of the transcript but also drops the reaction itself.

messages_recent has the same gap. An agent checks it to see who is waiting on me, and a text I hearted looks unanswered there too.

## Scope

- Each message from messages_history and messages_search carries `reactions`: who reacted, with what, and when.
- Each conversation from messages_recent carries `last_message_reactions`, the same list for its last message.
- The six classic tapbacks, any-emoji reactions, and sticker reactions. A reaction that was changed or taken back reads the way Messages shows it now.
- The three tool descriptions say reactions are there, so an agent knows a reaction can be the answer.

## Out of scope

- Sending a reaction. The Messages dictionary has no command for it and chat.db is read-only by rule.
- Reactions that arrive as ordinary text, like `Loved "lunch friday?"` over SMS. Messages stores those as messages and they already read as messages.
- Stickers dropped onto a bubble (type 1000), and poll votes (type 4000).
- Reactions to anything but the last message in messages_recent. messages_history has the rest.
- New tools, new switches, or permission changes. The catalog stays at thirty-three actions.

## Design

- A reaction is its own row in `message`. `associated_message_type` 2000 to 2005 are love, like, dislike, laugh, emphasize, and question. 2006 is any other emoji, held in `associated_message_emoji`, and 2007 is a sticker. The same numbers plus 1000 take the reaction back. Apple does not document this; the numbers match the open source imessage-database crate.
- `associated_message_guid` names the message reacted to, as `p:N/GUID` for part N of a message, `bp:GUID` for a link or app bubble, or the GUID alone. Bubbles and bare GUIDs count as part 0.
- `MessageReaction` holds `sender`, `emoji`, and `at`. The sender is "me" or a handle, the same as a message's sender. The classic six read as ❤️ 👍 👎 😂 ‼️ ❓, a sticker reads "(sticker)", and an emoji row without its emoji reads "(emoji)".
- ChatDatabase reads a chat's reaction rows once per call, oldest first, and replays them. A person has one reaction on each part of a message, so a new one replaces the old one. Taking one back only clears it when it matches the current reaction, so the order Messages writes a change in does not matter. What is left is grouped by message GUID, oldest first.
- Nothing filters on the service, so an RCS or SMS reaction stored as a reaction row reads the same as an iMessage one.
- `associated_message_emoji` is checked with PRAGMA table_info. A database without it still reads, and only the emoji itself is missing.
- Reaction rows still never count as messages. Previews, `last_from_me`, `last_at`, unread counts, limits, and the order of conversations stay as they were.

## Test plan

Failing tests first, in ChatDatabaseTests against the fixture database:

- history lists each classic tapback with its emoji, sender, and time, and "me" for mine, without adding a row to the transcript.
- an any-emoji reaction and a sticker.
- all three GUID forms reach their message.
- a changed reaction shows only the new one, whichever order the rows were written in, and a removed one is gone. Someone else's reaction stays.
- search carries reactions, with matches from more than one conversation.
- recent carries reactions on the last message only, and the preview, `last_from_me`, `last_at`, and unread count do not move.
- a database without `associated_message_emoji` still reads.

In MessagesToolsTests: the JSON has `reactions` and `last_message_reactions` with `sender`, `emoji`, and `at`.

Integration, gated behind HONEYCRISP_INTEGRATION=1 and run on my Mac: the real chat.db has reactions in recent conversations, and each has a sender and an emoji. Live, before merge: react to an iMessage and to an RCS message, and check both in messages_history.

## Acceptance criteria

- `swift build` and `swift test` pass, with red evidence in the commit body.
- A text I hearted shows my heart in messages_history, messages_search, and messages_recent.
- A reaction I took back does not show.
- The catalog stays at thirty-three actions.
- AGENTS.md records how reactions are read in the same commit as the code.
