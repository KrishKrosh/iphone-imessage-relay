import CryptoKit
import Foundation

struct Message: Codable, Equatable {
    var id, conversation, sender, date, text, type: String

    /// The shortcut writes each message as one block of text:
    ///   <sep>D<date><sep>S<sender><sep>C<conversation><sep>T<type><sep>B<text>
    /// <sep> is random for each request, so nothing inside a message can fake a field.
    static func parse(_ raw: String, separator: String) -> [Message] {
        var seen: [String: Int] = [:]
        return raw.components(separatedBy: separator + "D").dropFirst().compactMap { block in
            let parts = block.components(separatedBy: separator)
            func field(_ key: Character) -> String { parts.dropFirst().first { $0.first == key }.map { $0.dropFirst().trimmed } ?? "" }
            guard let date = Date(input: parts[0][...].trimmed) else { return nil }
            let kind = field("T")
            var m = Message(id: "", conversation: field("C"), sender: field("S"), date: date.formatted(.iso8601), text: field("B"), type: kind.isEmpty || kind == "Unspecified" ? "Message" : kind)
            // Shortcuts on iOS 27 has no ID for a message, so this makes one that is the same every time. Exact twins are numbered.
            let print = SHA256.hash(data: Data([m.date, m.sender, m.conversation, m.type, m.text].joined(separator: "\u{0}").utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            seen[print, default: 0] += 1
            m.id = seen[print] == 1 ? print : "\(print)-\(seen[print]!)"
            return m
        }
    }
}

extension Date {
    /// Reads 2026-12-30, 2026-12-30T09:00:00, 2026-12-30T09:00:00Z or 2026-12-30T09:00:00+02:00. Without a time zone it means the phone's.
    init?(input: String, timeZone: TimeZone = .current) {
        // A "+" in a web address arrives as a space.
        let s = input.replacing(/\ (\d\d:?\d\d)$/) { "+\($0.1)" }.replacing(/\.\d+/, with: "")
        let form = DateFormatter()
        form.locale = Locale(identifier: "en_US_POSIX"); form.timeZone = timeZone; form.isLenient = false
        for format in ["yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ssXX", "yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            form.dateFormat = format
            if let date = form.date(from: s) { self = date; return }
        }
        return nil
    }
}

/// Phone numbers must carry a country code: guessing one could text a stranger.
func recipient(_ input: String) -> String? {
    let s = input[...].trimmed
    if s.count <= 254, s.wholeMatch(of: /[^\s@,;<>"]+@[^\s@,;<>"]+\.[^\s@,;<>".]+/) != nil { return s.lowercased() }
    let digits = s.replacing(/[\s().\-]/, with: "")
    return digits.wholeMatch(of: /\+[1-9]\d{7,14}/) != nil ? digits : nil
}
