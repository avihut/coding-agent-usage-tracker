import Foundation

/// The notice that saved resets are on (spec §10): one row for each sign-in,
/// there until a person dismisses it. NOTHING IS ASKED FOR A SIGN-IN BEFORE A
/// FACE SHOWED IT, and only `MeteringHost.noticesShown` says that one did: the
/// ordinary "seen" is sent for rows nobody could read.
extension Notice {
    /// `owner` is `SavedResetsLedger.owner(of:)`. One sign-in in two folders
    /// has one switch, and so one notice.
    static func savedResetsOnID(owner: String) -> String { "savedResetsOn|\(owner)" }

    var isAboutSavedResetsOn: Bool { kindValue == .savedResetsOn }
}

extension NoticeDetector {
    /// `signIn` is whoever is signed in to this folder now. Returns whether the
    /// ledger changed.
    @discardableResult
    static func apply(
        savedResetsOf signIn: String?, standing: SavedResetsSwitch.Standing?, now: Date,
        into ledger: inout NoticeLedger, profileID: String = StorageScope.defaultProfileID
    ) -> Bool {
        // Somebody who isn't here any more: a face would show it under the name
        // of who is. One that was shown stays while nobody is signed in.
        var changed = ledger.remove {
            $0.isAboutSavedResetsOn && $0.profileIDOrDefault == profileID && $0.owner != signIn
                && ($0.seenAt == nil || signIn != nil)
        }
        guard let signIn, let standing else { return changed }
        let id = Notice.savedResetsOnID(owner: signIn)
        switch standing {
        case .turnedOff:
            changed = ledger.remove { $0.id == id } || changed
        case .on:
            // A person turned it on by hand, beside the same words.
            changed = ledger.remove { $0.id == id && $0.seenAt == nil } || changed
        case .notShown:
            // Shown, and yet no date: the settings were lost. Once more.
            changed = ledger.remove { $0.id == id && $0.seenAt != nil } || changed
            changed = ledger.record(
                Notice(
                    id: id, kind: Notice.Kind.savedResetsOn.rawValue, occurredAt: now, recordedAt: now,
                    profileID: profileID, owner: signIn), now: now) || changed
        }
        return changed
    }

    /// Turned off, or in a folder that isn't metered any more.
    @discardableResult
    static func forgetSavedResetsOn(
        in ledger: inout NoticeLedger, where isGone: (_ notice: Notice, _ owner: String) -> Bool
    ) -> Bool {
        ledger.remove { notice in
            notice.isAboutSavedResetsOn && (notice.owner.map { isGone(notice, $0) } ?? true)
        }
    }
}
