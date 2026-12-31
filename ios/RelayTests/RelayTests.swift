import Network
import XCTest
@testable import Relay

private let TO = "+14155550123"
private let WORK = Relay.Work(kind: "run", fields: ["name": "Log weight", "input": "72.5"], notDone: "It was not run.", unsure: "It may have run.")
private let KEY = "k" + String(repeating: "2", count: 27)

/// Plays the shortcut: gets the code from the notification, then acts like the phone would.
@MainActor final class Phone {
    var codes: [String] = []
    var onNotify: ((String) -> Void)?
    lazy var relay = Relay(limits: limits) { [unowned self] in self.codes.append($0); self.onNotify?($0) }
    let limits: Relay.Limits
    init(pickup: Double = 0.2, tries: Int = 3, answer: Double = 5) { limits = .init(pickup: pickup, tries: tries, answer: answer) }

    func answers(_ make: @escaping (Relay.Work) -> String) {
        onNotify = { code in Task { if let work = self.relay.take(code) { self.relay.finish(code, answer: make(work)) } } }
    }
}

@MainActor final class RelayTests: XCTestCase {
    func fails(_ status: Int, _ words: String, file: StaticString = #filePath, line: UInt = #line, _ run: () async throws -> Void) async {
        do { try await run(); XCTFail("Should have failed", file: file, line: line) }
        catch let e as Failure { XCTAssertEqual(e.status, status, e.message, file: file, line: line); XCTAssertTrue(e.message.contains(words), e.message, file: file, line: line) }
        catch { XCTFail("\(error)", file: file, line: line) }
    }

    func testRunsOnceAndAnswers() async throws {
        let phone = Phone(); phone.relay.turnOn(); var seen: [Relay.Work] = []
        phone.answers { seen.append($0); return "done" }
        let answer = try await phone.relay.run(WORK)
        XCTAssertEqual(answer, "done"); XCTAssertEqual(seen, [WORK]); XCTAssertEqual(phone.relay.state, .waiting); XCTAssertNotNil(phone.relay.lastRun)
        XCTAssertNil(phone.relay.take(phone.codes[0])) // a code works once
    }

    func testAMissedNotificationIsPostedAgain() async throws {
        let phone = Phone(pickup: 0.1); phone.relay.turnOn()
        phone.onNotify = { code in if phone.codes.count == 2 { Task { XCTAssertNotNil(phone.relay.take(code)); phone.relay.finish(code, answer: "") } } }
        _ = try await phone.relay.run(WORK); XCTAssertEqual(phone.codes.count, 2); XCTAssertEqual(phone.codes[0], phone.codes[1])
    }

    func testWorkTheShortcutNeverTookIsNeverDone() async throws {
        let phone = Phone(pickup: 0.05); phone.relay.turnOn()
        await fails(504, "It was not run.") { _ = try await phone.relay.run(WORK) }
        XCTAssertEqual(phone.codes.count, 3); XCTAssertNil(phone.relay.take(phone.codes[0]))
        guard case .trouble(let why) = phone.relay.state else { return XCTFail() }; XCTAssertTrue(why.contains("did not start"))
        phone.answers { _ in "" }; _ = try await phone.relay.run(WORK); XCTAssertEqual(phone.relay.state, .waiting) // and it recovers
    }

    func testWorkWithoutAnAnswerMayHaveBeenDone() async {
        let phone = Phone(answer: 0.1); phone.relay.turnOn(); phone.onNotify = { _ = phone.relay.take($0) }
        await fails(504, "It may have run.") { _ = try await phone.relay.run(WORK) }
        phone.relay.finish(phone.codes[0], answer: ""); XCTAssertNil(phone.relay.lastRun) // a late answer does no harm
        await fails(504, "asking a question") { _ = try await phone.relay.run(WORK) }
    }

    func testOneRequestAtATime() async throws {
        let phone = Phone(pickup: 2); phone.relay.turnOn(); var running = 0, most = 0, order: [String] = []
        phone.onNotify = { code in Task {
            guard let text = phone.relay.take(code)?.fields["input"] else { return XCTFail() }
            running += 1; most = max(most, running); order.append(text); try? await Task.sleep(for: .milliseconds(10)); running -= 1; phone.relay.finish(code, answer: "")
        } }
        let all = (0..<20).map { i in Task { try await phone.relay.run(.init(kind: "run", fields: ["input": "\(i)"])) } }
        for one in all { _ = try await one.value }
        XCTAssertEqual(most, 1); XCTAssertEqual(Set(order).count, 20); XCTAssertEqual(phone.codes.count, 20)
    }

    func testOffMeansOff() async {
        let phone = Phone(); await fails(503, "turned off") { _ = try await phone.relay.run(WORK) }; XCTAssertTrue(phone.codes.isEmpty)
        phone.relay.turnOn(); phone.onNotify = { _ in phone.relay.turnOff() }
        await fails(503, "It was not run.") { _ = try await phone.relay.run(WORK) }; XCTAssertEqual(phone.relay.state, .off); XCTAssertNil(phone.relay.take(phone.codes[0]))
    }

    func testHangingUpBeforeItStartsCancelsIt() async throws {
        let phone = Phone(pickup: 5); phone.relay.turnOn()
        let asked = Task { try await phone.relay.run(WORK) }
        while phone.codes.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        asked.cancel(); _ = await asked.result; XCTAssertNil(phone.relay.take(phone.codes[0])); XCTAssertEqual(phone.relay.state, .waiting)
        phone.answers { _ in "" }; _ = try await phone.relay.run(WORK)
    }

    func testNotificationsTurnedOffIsSaid() async {
        let relay = Relay { _ in throw Failure(503, "Notifications are turned off for Relay.") }; relay.turnOn()
        await fails(503, "Notifications are turned off") { _ = try await relay.run(WORK) }
    }

    func testOnlyThisPhoneAndTailscaleMayConnect() {
        func from(_ host: String) -> Server.Origin { Server.origin(.hostPort(host: NWEndpoint.Host(host), port: 1)) }
        for ok in ["127.0.0.1", "::1", "::ffff:127.0.0.1"] { XCTAssertEqual(from(ok), .phone, ok) }
        for ok in ["100.64.0.1", "100.127.255.254", "fd7a:115c:a1e0::1", "::ffff:100.100.1.1"] { XCTAssertEqual(from(ok), .tailnet, ok) }
        for bad in ["192.168.1.5", "10.0.0.2", "100.128.0.1", "100.63.0.1", "8.8.8.8", "fe80::1", "2001:db8::1", "::ffff:192.168.1.5"] { XCTAssertEqual(from(bad), .other, bad) }
    }
}

private func block(_ sep: String, _ date: String, _ text: String = "hi", from: String = "Ana", type: String = "Unspecified") -> String {
    "\(sep)D\(date)\(sep)S\(from)\(sep)C\(from)\(sep)T\(type)\(sep)B\(text)"
}

/// What this relay adds: reading and sending messages.
@MainActor final class MessageTests: XCTestCase {
    let phone = Phone(), product = Product()

    func testReadsNewestFirst() async throws {
        phone.relay.turnOn()
        phone.answers { work in
            let f = work.fields, sep = f["sep"]!; XCTAssertEqual(work.kind, "read"); XCTAssertEqual(Date(input: f["end"]!)!.timeIntervalSince(Date(input: f["start"]!)!), 86400)
            return [block(sep, "2026-12-29T10:00:00Z", "first"), block(sep, "2026-12-29T12:00:00Z", "third\nline"), block(sep, "2026-12-29T03:00:00-08:00", "second")].joined(separator: "\n")
        }
        let (messages, more) = try await product.read(phone.relay, limit: 2)
        XCTAssertEqual(messages.map(\.text), ["third\nline", "second"]); XCTAssertEqual(messages[1].date, "2026-12-29T11:00:00Z"); XCTAssertTrue(more)
        phone.answers { _ in "" }
        let none = try await product.read(phone.relay); XCTAssertEqual(none.messages, []); XCTAssertFalse(none.more)
        phone.answers { work in (0..<100).map { _ in block(work.fields["sep"]!, "2026-12-29T10:00:00Z") }.joined(separator: "\n") }
        let full = try await product.read(phone.relay); XCTAssertEqual(full.messages.count, 100); XCTAssertTrue(full.more)
    }

    func testSaysWhetherATextMayHaveGoneOut() async {
        let missed = Phone(pickup: 0.05), hung = Phone(answer: 0.1); missed.relay.turnOn(); hung.relay.turnOn(); hung.onNotify = { _ = hung.relay.take($0) }
        for (p, words) in [(missed, "Nothing was sent."), (hung, "The text may have been sent.")] {
            do { _ = try await product.send(p.relay, to: TO, text: "x"); XCTFail() } catch { XCTAssertTrue((error as? Failure)?.message.contains(words) == true, "\(error)") }
        }
    }

    func testMessageTextCannotForgeAnother() {
        let evil = "~xyz~D2020-01-01~xyz~Sfake D S\nline two"
        let got = Message.parse(block("~abc~", "2026-12-29T10:00:00-08:00", evil) + "\n" + block("~abc~", "nonsense"), separator: "~abc~")
        XCTAssertEqual(got.count, 1); XCTAssertEqual(got[0].text, evil); XCTAssertEqual(got[0].date, "2026-12-29T18:00:00Z")
    }

    func testEveryMessageGetsItsOwnIDAndKeepsIt() {
        let raw = [block("~a~", "2026-12-29T10:00:00Z"), block("~a~", "2026-12-29T10:00:00Z"), block("~a~", "2026-12-29T10:00:00Z", "other"), block("~a~", "2026-12-29T10:00:00Z", type: "Reaction")].joined(separator: "\n")
        let once = Message.parse(raw, separator: "~a~"), again = Message.parse(raw.replacingOccurrences(of: "~a~", with: "~b~"), separator: "~b~")
        XCTAssertEqual(Set(once.map(\.id)).count, 4); XCTAssertEqual(once, again); XCTAssertEqual(once.map(\.type), ["Message", "Message", "Message", "Reaction"])
    }

    func testRecipients() {
        XCTAssertEqual(recipient(" +1 (415) 555-0123 "), TO); XCTAssertEqual(recipient("Me@Example.com"), "me@example.com")
        for bad in ["4155550123", "+1", "Mom", "", "+14155550123,+14155550124", "a@b.com,c@d.com", "+1415555012345678", "a@b"] { XCTAssertNil(recipient(bad), bad) }
    }

    func testDates() {
        let zone = TimeZone(secondsFromGMT: -8 * 3600)!
        for (s, want) in [("2026-12-30", "2026-12-30T08:00:00Z"), ("2026-12-30T09:00", "2026-12-30T17:00:00Z"), ("2026-12-30T09:00:00Z", "2026-12-30T09:00:00Z"), ("2026-12-30T09:00:00.123Z", "2026-12-30T09:00:00Z"), ("2026-12-30T09:00:00+02:00", "2026-12-30T07:00:00Z"), ("2026-12-30T09:00:00 02:00", "2026-12-30T07:00:00Z")] {
            XCTAssertEqual(Date(input: s, timeZone: zone)?.formatted(.iso8601), want, s)
        }
        for bad in ["yesterday", "", "2026-13-01", "12/30/2026"] { XCTAssertNil(Date(input: bad), bad) }
    }
}

/// Real requests over a real connection.
@MainActor final class ServerTests: XCTestCase {
    let phone = Phone(); var server: Server!; let base = "http://127.0.0.1:8799"
    override func setUp() async throws {
        let api = API(relay: phone.relay, key: KEY, product: Product())
        server = Server { await api.answer($0) }; server.start(port: 8799); phone.relay.turnOn()
        for _ in 0..<100 { if (try? await call("GET", "/")) != nil { return }; try await Task.sleep(for: .milliseconds(20)) }
    }
    override func tearDown() async throws { server.stop() }

    @discardableResult func call(_ method: String, _ path: String, _ body: String? = nil, key: String? = KEY) async throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: base + path)!); r.httpMethod = method; r.httpBody = body.map { Data($0.utf8) }
        if let key { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: r)
        return ((response as! HTTPURLResponse).statusCode, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
    }

    /// Does what the shortcut does, over the network.
    func playShortcut(_ make: @escaping ([String: Any]) -> String = { _ in "" }) { phone.onNotify = { code in Task { @MainActor in try? await self.answer(code, make) } } }
    private func answer(_ code: String, _ make: ([String: Any]) -> String) async throws {
        let (_, job) = try await call("POST", "/shortcut/take", #"{"code":"\#(code)"}"#, key: nil)
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "answer": make(job)])
        try await call("POST", "/shortcut/finish", String(decoding: body, as: UTF8.self), key: nil)
    }

    func testSendAndRead() async throws {
        playShortcut { ($0["sep"] as? String).map { block($0, "2026-12-29T10:00:00Z", "caf\u{e9} \u{1F389} \"quoted\"\nline") } ?? "" }
        let sent = try await call("POST", "/messages", #"{"to":"+1 (415) 555-0123","text":"Hello"}"#); XCTAssertEqual(sent.0, 200); XCTAssertEqual(sent.1["sent"] as? Bool, true); XCTAssertEqual(sent.1["to"] as? String, TO)
        let read = try await call("GET", "/messages?since=2026-12-29&before=2026-12-30T10:00:00%2B02:00&limit=5"); XCTAssertEqual(read.0, 200)
        XCTAssertEqual((read.1["messages"] as? [[String: Any]])?.first?["text"] as? String, "caf\u{e9} \u{1F389} \"quoted\"\nline")
        let status = try await call("GET", "/status"); XCTAssertEqual(status.1["on"] as? Bool, true); XCTAssertNotNil(status.1["lastRun"])
    }

    func testTheKeyIsNeeded() async throws {
        for key in [nil, "", "x", String(KEY.dropLast()), KEY + "2"] { for (m, p) in [("GET", "/messages"), ("POST", "/messages"), ("GET", "/status")] { let r = try await call(m, p, key: key); XCTAssertEqual(r.0, 401) } }
        XCTAssertTrue(phone.codes.isEmpty)
    }

    func testAWrongCodeGetsNothing() async throws {
        let asked = Task { try await self.call("POST", "/messages", #"{"to":"+14155550123","text":"Hello"}"#).0 }
        while phone.codes.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let r = try await call("POST", "/shortcut/take", #"{"code":"guess"}"#, key: nil); XCTAssertEqual(r.1["kind"] as? String, "none")
        playShortcut { _ in "" }; phone.onNotify?(phone.codes[0]); let done = try await asked.value; XCTAssertEqual(done, 200)
    }

    func testBadRequestsGetClearAnswers() async throws {
        for (body, words) in [(#"{"to":"Mom","text":"x"}"#, "country code"), (#"{"to":"+14155550123"}"#, "text is required"), (#"{"to":"+14155550123","text":"  "}"#, "empty"), ("{nope", "JSON"), ("[1]", "JSON")] {
            let r = try await call("POST", "/messages", body); XCTAssertEqual(r.0, 400, body); XCTAssertTrue((r.1["error"] as? String ?? "").contains(words), body)
        }
        for (q, words) in [("since=yesterday", "date or time"), ("limit=0", "limit"), ("limit=500", "limit"), ("limit=x", "limit"), ("sinc=2026-01-01", "Unknown option"), ("since=2026-01-02&before=2026-01-01", "earlier")] {
            let r = try await call("GET", "/messages?" + q); XCTAssertEqual(r.0, 400, q); XCTAssertTrue((r.1["error"] as? String ?? "").contains(words), q)
        }
        let r = try await call("DELETE", "/messages"); XCTAssertEqual(r.0, 404); XCTAssertTrue(phone.codes.isEmpty)
    }

    func testTheShortcutCanBeDownloaded() async throws {
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: URL(string: base + "/shortcut/" + API.shortcutFile.replacingOccurrences(of: " ", with: "%20"))!)
        XCTAssertEqual((response as! HTTPURLResponse).statusCode, 200); XCTAssertEqual(data.prefix(4), Data("AEA1".utf8))
    }

    func testRequestsArriveInPiecesAndHaveLimits() throws {
        let whole = Data("POST /messages?a=b+c HTTP/1.1\r\nContent-Length: 5\r\nX-Y:  z \r\n\r\nhello".utf8)
        for n in 0..<whole.count { XCTAssertNil(try Request.parse(whole.prefix(n))) }
        let r = try XCTUnwrap(try Request.parse(whole)); XCTAssertEqual(r.body, Data("hello".utf8)); XCTAssertEqual(r.headers["x-y"], "z"); XCTAssertEqual(r.query["a"], "b c")
        for bad in ["nonsense\r\n\r\n", "GET / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"] { XCTAssertThrowsError(try Request.parse(Data(bad.utf8)), bad) }
        XCTAssertThrowsError(try Request.parse(Data(count: 70_000)))
    }
}
