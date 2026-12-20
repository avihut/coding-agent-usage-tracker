import Foundation

/// How a face draws an account that can't be used — its sign-in or its plan
/// lapsed (`UsageError.blocksAccount`, 2026-12-03, user-directed): labelled
/// as such, at the last level read, in the spent-limit red, with no
/// forecast and no countdown. Exhausted, not merely stale: the account
/// waits on its owner, not on a window.

extension MenuBarSegment {
    /// The same segment drawn as a blocked account's: its last percent at
    /// the `critical` level (the bar's spent-limit red — the badge, the red
    /// fill), with nothing a forecast or a reset says, so no countdown runs.
    public var blocked: MenuBarSegment {
        MenuBarSegment(tag: tag, percent: percent, level: .critical)
    }
}

extension UsageFormatting {
    /// "Can't be used · last read 12:47" — what a blocked account's meters
    /// and strip row say in place of resets and forecasts. The stamp is the
    /// reading's own; without one, the first half alone.
    public static func blockedCaption(
        readAt: Date?, now: Date, calendar: Calendar = .current,
        timeZone: TimeZone = .current, locale: Locale = .current
    ) -> String {
        guard let readAt else { return "Can't be used" }
        return "Can't be used · last read "
            + updatedStamp(readAt, now: now, calendar: calendar, timeZone: timeZone, locale: locale)
    }
}
