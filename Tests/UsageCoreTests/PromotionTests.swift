import Foundation
import Testing

@testable import UsageCore

/// Reading the vendor's promotions off the agent's own record. The capture
/// is `real-2026-12-24-promotion.json`: a running offer, its banner, and two
/// dated entries that are NOT offers (the snow, the holiday letter). Its ids
/// are made up.
@Suite("Promotions: reading")
struct PromotionTests {
    static let now = DigestQueryTests.iso("2026-12-24T20:00:00Z")
    static let offer = Promotion(
        label: "Up to 2x", startsAt: DigestQueryTests.iso("2026-12-21T19:00:00Z"),
        endsAt: DigestQueryTests.iso("2027-01-04T00:00:00Z"), multiplier: 2)

    /// The same, as the capture has it: with the sentence.
    static let captured = Promotion(
        label: offer.label, startsAt: offer.startsAt, endsAt: offer.endsAt, multiplier: 2,
        words: VendorWords(
            headline: "2x usage and a free reset",
            text: "As a holiday gift, you get up to 2x usage until Jan 3 at 4 pm PT, plus a limit reset "
                + "to use by Dec 24 at clau.de/reset. Usage limits and terms apply: clau.de/2x-terms",
            source: "Anthropic's words, from Claude Code"))

    /// The capture with a made-up sign-in, edited by `edit`.
    static func record(
        writtenAt: Date? = nil, email: String = "a@example.com",
        edit: (inout [String: Any]) -> Void = { _ in }
    ) throws -> Data {
        var file = try #require(
            try JSONSerialization.jsonObject(with: loadFixture("real-2026-12-24-promotion"))
                as? [String: Any])
        file["oauthAccount"] = [
            "accountUuid": "u-\(email)", "organizationUuid": "o", "emailAddress": email,
        ]
        if let writtenAt { file["cachedFeatureFlagsAt"] = writtenAt.timeIntervalSince1970 * 1000 }
        var flags = file["cachedFeatureFlags"] as? [String: Any] ?? [:]
        edit(&flags)
        file["cachedFeatureFlags"] = flags
        return try JSONSerialization.data(withJSONObject: file)
    }

    private func read(_ data: Data) throws -> AccountRecord {
        let file = FileManager.default.temporaryDirectory.appending(path: "promo-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return ClaudeAccountIdentitySource(fileURL: file).currentRecord()
    }

    /// The offers read from the capture with its one offer's entry replaced.
    private func offers(_ entry: Any, banners: Bool = false) throws -> [Promotion] {
        try read(Self.record { flags in
            flags = ["some_new_code_name": entry]
            if banners { flags["tengu_rate_limit_promo_notices"] = [["text": "x"]] }
        }).promotions?.promotions ?? []
    }

    private func entry(_ changes: [String: Any] = [:]) -> [String: Any] {
        var entry: [String: Any] = [
            "from": "2026-12-21T19:00:00Z", "to": "2027-01-04T00:00:00Z", "label": "2x",
        ]
        for (key, value) in changes { entry[key] = value }
        return entry
    }

    @Test("the capture holds one offer, and neither look-alike")
    func capture() throws {
        let record = try read(Self.record())
        #expect(record.identity?.email == "a@example.com")
        #expect(record.promotions?.promotions == [Self.captured])
        #expect(record.promotions?.writtenAt == Date(timeIntervalSince1970: 1_798_145_987.227))
    }

    @Test("an entry is known by its shape, whatever it is called")
    func shape() throws {
        #expect(try offers(entry()).map(\.label) == ["2x"])
        #expect(try offers(entry(["partialLabel": "Up to 2x"])).map(\.label) == ["Up to 2x"])
        #expect(try offers(entry(["partialLabel": 7])).map(\.label) == ["2x"])
        #expect(try offers(entry(["label": "50% more"])).map(\.label) == ["50% more"])
        // A label that states no amount needs the banner beside it.
        #expect(try offers(entry(["label": "Holiday"])).isEmpty)
        #expect(try offers(entry(["label": "Holiday"]), banners: true).map(\.label) == ["Holiday"])
    }

    @Test("anything else is no offer, never an error", arguments: [
        "from", "to", "label",
    ])
    func missingField(field: String) throws {
        var without = entry()
        without[field] = nil
        #expect(try offers(without, banners: true).isEmpty)
        #expect(try offers(entry([field: 5]), banners: true).isEmpty)
        #expect(try offers(entry([field: "soon!"]), banners: true).isEmpty)
    }

    @Test("odd values and impossible dates are no offer")
    func malformed() throws {
        for odd in [NSNull(), true, "2x", [1, 2], ["from": ["x"]]] as [Any] {
            #expect(try offers(odd, banners: true).isEmpty)
        }
        #expect(try offers(entry(["to": "2026-12-20T00:00:00Z"])).isEmpty)
        // An "offer" without a real end is how the plan works.
        #expect(try offers(entry(["to": "2099-01-01T00:00:00Z"])).isEmpty)
    }

    @Test("a label is one short plain line, never a link", arguments: [
        "", "   ", "2x\nmore", "2x \u{202E}evil", "2x\u{1B}[31m", "2x https://a.example",
        "2x at clau.de", "<b>2x</b>", "2x for everyone who signs up now",
    ])
    func labels(label: String) throws {
        #expect(try offers(entry(["label": label]), banners: true).isEmpty)
        #expect(try offers(entry(["partialLabel": label])).map(\.label) == ["2x"])
    }

    @Test("the number a label states, only where it is plain", arguments: [
        ("2x", nil, 2), ("2X", nil, 2), ("2 ×", nil, 2), ("1.5x", nil, 1.5), ("1,5x", nil, 1.5),
        ("50% more", nil, 1.5), ("Up to 50 % More", nil, 1.5), ("2x", "Up to 2x", 2),
        // The other label states no amount: nothing to disagree with.
        ("2x", "Holiday", 2),
        ("50%", nil, nil), ("50% off", nil, nil), ("2–3x", nil, nil), ("1x", nil, nil), ("0.5x", nil, nil),
        ("0% more", nil, nil), ("20x", nil, nil), ("2x for 7 days", nil, nil), ("2xy", nil, nil),
        ("2x", "Up to 3x", nil), ("2x", "50%", nil),
    ] as [(String, String?, Double?)])
    func multiplier(label: String, partial: String?, expected: Double?) throws {
        let read = try offers(entry(["label": label, "partialLabel": partial ?? NSNull()] as [String: Any]))
        try #require(read.count == 1)
        #expect(read[0].multiplier == expected)
    }

    @Test("no amount, no number, though it is an offer")
    func noNumber() throws {
        let read = try offers(entry(["label": "Holiday"]), banners: true)
        #expect(read.count == 1 && read[0].multiplier == nil)
    }

    @Test("flags of a new shape don't cost the sign-in, nor the other way round")
    func independent() throws {
        var file = try #require(
            try JSONSerialization.jsonObject(with: Self.record()) as? [String: Any])
        for odd in [NSNull(), "x", [1]] as [Any] {
            file["cachedFeatureFlags"] = odd
            let record = try read(JSONSerialization.data(withJSONObject: file))
            #expect(record.identity != nil && record.promotions == nil)
        }
        let unsigned = try read(loadFixture("real-2026-12-24-promotion"))
        #expect(unsigned.identity == nil && unsigned.promotions?.promotions.count == 1)
        #expect(try read(Data("not json".utf8)) == AccountRecord(identity: nil))
    }

    @Test("a record is trusted while recent and written for this sign-in")
    func trust() {
        let written = Self.now
        let reading = PromotionReading(promotions: [Self.offer], writtenAt: written)
        #expect(reading.isRecent(at: written.addingTimeInterval(3 * 86400)))
        #expect(!reading.isRecent(at: written.addingTimeInterval(3 * 86400 + 1)))
        #expect(!reading.isRecent(at: written.addingTimeInterval(-3600)))
        #expect(reading.belongs(toSignInSince: nil))
        #expect(!reading.belongs(toSignInSince: written.addingTimeInterval(1)))
        let undated = PromotionReading(promotions: [Self.offer], writtenAt: nil)
        #expect(!undated.isRecent(at: written) && !undated.belongs(toSignInSince: nil))
    }

    @Test("it runs from its start up to its end")
    func running() {
        #expect(!Self.offer.isRunning(at: Self.offer.startsAt.addingTimeInterval(-1)))
        #expect(Self.offer.isRunning(at: Self.offer.startsAt))
        #expect(!Self.offer.isRunning(at: Self.offer.endsAt))
    }

    @Test("the words")
    func words() {
        let jerusalem = TimeZone(identifier: "Asia/Jerusalem")!
        #expect(UsageFormatting.promotionText(label: "Up to 2x") == "Up to 2x usage")
        #expect(UsageFormatting.promotionText(label: "50% more") == "50% more")
        #expect(
            UsageFormatting.promotionEndsText(
                Self.offer.endsAt, timeZone: jerusalem, locale: Locale(identifier: "en_US_POSIX"))
                == "ends Jan 4, 02:00")
    }
}
