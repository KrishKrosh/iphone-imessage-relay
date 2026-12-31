import SwiftUI

/// Everything that makes this relay the one it is. The files around it are shared with
/// https://github.com/KrishKrosh/iphone-shortcut-relay, which this project is built on.
///
/// This one reads and sends messages.
@MainActor final class Product {
    static let name = "iMessage Relay"
    /// The name of the shortcut that comes with the app.
    static let shortcut = "iMessage Relay"
    /// Must match PORT in shortcut/build.py. Give each relay its own, so several fit on one phone.
    static let port: UInt16 = 8765
    static let destination = "Messages"
    static let whenOff = "Messages are not being read or sent."
    nonisolated static let colour = Color(red: 0.04, green: 0.33, blue: 0.96)
    /// The title of an extra setup step, or nil for none.
    static let lastStep: String? = nil

    /// The shortcut reads at most this many messages at a time. Must match LIMIT in shortcut/build.py.
    static let readLimit = 100

    private struct Sent: Encodable { var sent = true; let to, text: String }
    private struct Found: Encodable { let messages: [Message], more: Bool }

    /// Answers a request that already has the right key, or returns nil if there is no such thing.
    func answer(_ r: Request, _ relay: Relay) async throws -> Response? {
        switch (r.method, r.path) {
        case ("GET", "/messages"):
            if let unknown = r.query.keys.first(where: { !["since", "before", "limit"].contains($0) }) { throw Failure(400, "Unknown option: \(unknown). Use since, before or limit.") }
            let found = try await read(relay, since: time("since", r.query), before: time("before", r.query), limit: r.query["limit"].map { Int($0) ?? 0 } ?? Self.readLimit)
            return .json(Found(messages: found.messages, more: found.more))
        case ("POST", "/messages"):
            let body = try r.fields()
            let sent = try await send(relay, to: Request.text("to", in: body), text: Request.text("text", in: body))
            return .json(Sent(to: sent.to, text: sent.text))
        default: return nil
        }
    }

    /// Returns once the text has been handed to Messages.
    func send(_ relay: Relay, to: String, text: String) async throws -> (to: String, text: String) {
        guard let to = recipient(to) else { throw Failure(400, "to must be one phone number with its country code, such as +14155550123, or one email address.") }
        guard !text[...].trimmed.isEmpty else { throw Failure(400, "The text is empty.") }
        guard text.count <= 4000 else { throw Failure(400, "The text is longer than 4000 characters.") }
        _ = try await relay.run(.init(kind: "send", fields: ["to": to, "text": text], notDone: "Nothing was sent.", unsure: "The text may have been sent. Check Messages before sending it again."))
        return (to, text)
    }

    /// The newest messages between two times. `more` means there may be older ones.
    func read(_ relay: Relay, since: Date? = nil, before: Date? = nil, limit: Int = readLimit) async throws -> (messages: [Message], more: Bool) {
        let end = before ?? .now.addingTimeInterval(60), start = since ?? end.addingTimeInterval(-86400)
        guard start < end else { throw Failure(400, "since must be earlier than before.") }
        guard (1...Self.readLimit).contains(limit) else { throw Failure(400, "limit must be from 1 to \(Self.readLimit).") }
        let separator = "~\(randomCode(18))~"
        let answer = try await relay.run(.init(kind: "read", fields: ["start": start.formatted(.iso8601), "end": end.formatted(.iso8601), "sep": separator]))
        let found = Message.parse(answer, separator: separator).sorted { $0.date > $1.date }
        return (Array(found.prefix(limit)), found.count >= Self.readLimit || found.count > limit)
    }

    private func time(_ name: String, _ query: [String: String]) throws -> Date? {
        guard let v = query[name] else { return nil }
        guard let date = Date(input: v) else { throw Failure(400, "\(name) must be a date or time such as 2026-12-30 or 2026-12-30T09:00:00Z.") }
        return date
    }

    func lastStepView(_ model: AppModel) -> some View { EmptyView() }
    func settings(_ model: AppModel) -> some View { EmptyView() }
}
