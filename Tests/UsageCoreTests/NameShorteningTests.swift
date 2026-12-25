import Foundation
import Testing

@testable import UsageCore

/// Account names on the panel's line of chips. Every character is one wide
/// here, so a line's room is a count of characters.
@Suite("Name shortening") struct NameShorteningTests {
    private func fit(_ names: [String], room: Double) -> [String] {
        NameShortening.fit(names, room: room) { Double($0.count) }
    }

    @Test("names that fit stay whole, however long")
    func whole() {
        let names = ["Client Northwind Trading", "W"]
        #expect(fit(names, room: 25) == names)
        #expect(fit([], room: 0) == [])
    }

    @Test("the longest name gives way, in the middle, and only as far as needed")
    func onlyAsNeeded() {
        #expect(fit(["Northwind", "Work"], room: 12) == ["Nort…ind", "Work"])
        #expect(fit(["Northwind", "Work"], room: 11) == ["Nor…ind", "Work"])
    }

    @Test("a line is used up to its last cut")
    func noFixedLength() {
        let names = ["Client Northwind Trading", "Personal projects", "Codex"]
        for room in 15..<46 {
            let used = fit(names, room: Double(room)).reduce(0) { $0 + $1.count }
            // One step can free a space or two beside the mark as well.
            #expect(used <= room && used >= room - 3, "room \(room), used \(used)")
        }
    }

    @Test("names that begin alike keep the ends that tell them apart")
    func alike() {
        let labels = fit(["Client Northwind Trading", "Client Northwind Training"], room: 24)
        #expect(Set(labels).count == 2)
        #expect(labels.allSatisfy { $0.hasPrefix("Client") && $0.hasSuffix("ing") })
    }

    @Test("no space is left beside the mark")
    func spaces() {
        #expect(NameShortening.cut("Client Northwind", keeping: 14) == "Client…rthwind")
        #expect(NameShortening.cut("Blue Sky Team", keeping: 10) == "Blue…Team")
    }

    @Test("a character of several code points is never split")
    func characters() {
        #expect(NameShortening.cut("👩‍👩‍👧‍👦 family 🇳🇿", keeping: 2) == "👩‍👩‍👧‍👦…🇳🇿")
    }

    @Test("a line with no room at all ends at both ends of each name")
    func noRoom() {
        #expect(fit(["Northwind", "Work", "Lab", "W"], room: 0) == ["N…d", "W…k", "Lab", "W"])
    }

    @Test("a pasted page as a name is measured a few hundred times, not once per character")
    func pasted() {
        var measured = 0
        let labels = NameShortening.fit([String(repeating: "a", count: 100_000)], room: 20) {
            measured += 1
            return Double($0.count)
        }
        #expect(labels[0].count == 20 && measured < 300)
    }
}
