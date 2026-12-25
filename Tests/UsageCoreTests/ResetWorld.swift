import Foundation

@testable import UsageCore

/// Invented resets, dates and accounts for the alerts and notices about saved
/// resets, as the digest carries them.
enum ResetWorld {
    static let calendar = calendar("Asia/Kolkata")
    static let locale = Locale(identifier: "en_US_POSIX")
    static let words = ClaudeProvider().savedResets!.words

    static let weeklyEnd = at("2027-01-10 14:15")
    static let fableEnd = at("2027-02-14 14:15")

    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private static func formatter(_ format: String, _ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    static func at(_ text: String, in calendar: Calendar = calendar) -> Date {
        formatter("yyyy-MM-dd HH:mm", calendar).date(from: text)!
    }

    static func stamp(_ date: Date, in calendar: Calendar = calendar) -> String {
        formatter("MMM d HH:mm", calendar).string(from: date)
    }

    static func weekly(
        _ count: Int = 1, end: Date? = weeklyEnd, startsAt: Date? = nil,
        _ availability: SavedReset.Availability = .now
    ) -> SavedReset {
        SavedReset(kind: .weekly, count: count, startsAt: startsAt, endsAt: end, availability: availability)
    }

    static let heldBack = weekly(1, .notNow)

    static func fable(_ count: Int = 1, end: Date? = fableEnd) -> SavedReset {
        SavedReset(kind: .model, model: "Fable", count: count, endsAt: end)
    }

    /// What the digest says at `now` of an answer that came at `checkedAt`.
    static func status(
        _ resets: [SavedReset], checkedAt: Date?, failingSince: Date? = nil,
        failure: SavedResetsFailure = .refused, owner: String? = "owner-a", now: Date
    ) -> SavedResetsStatus {
        SavedResetsStatus(
            SavedResetsInput(
                words: words, owner: owner,
                answer: .init(
                    resets: resets, checkedAt: checkedAt, failingSince: failingSince,
                    failure: failingSince == nil ? nil : failure),
                times: nil),
            now: now, calendar: calendar, locale: locale)
    }

    static func held(_ resets: [SavedReset], at now: Date, owner: String = "owner-a") -> [HeldReset] {
        HeldReset.list(in: status(resets, checkedAt: now, owner: owner, now: now), at: now)?.held ?? []
    }

    static func account(
        _ saved: SavedResetsStatus?, isOn: Bool = true, key: String = "default", name: String? = nil,
        announced: [Announcement]? = []
    ) -> AlertAccount {
        AlertAccount(
            key: key, providerID: "claude", agentName: "Claude Code", serviceName: "Claude", name: name,
            announced: announced, saved: saved, asksForSaved: isOn)
    }
}
