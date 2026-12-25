import Foundation

/// Several names on one line that may not have room for them all: cut in the
/// middle, so that names which begin alike keep their ends, and only as far
/// as it takes. The widest gives way first, so a short one stays whole.
public enum NameShortening {
    /// `names` as a line with `room` for their widths together can show them.
    /// Names that fit come back untouched. When even the shortest cuts don't
    /// fit, those are what comes back.
    public static func fit(_ names: [String], room: Double, width: (String) -> Double) -> [String] {
        guard names.map(width).reduce(0, +) > room else { return names }
        // More than any line here has room for: a page pasted as a name
        // would otherwise be measured once per character.
        let names = names.map { cut($0, keeping: 200) }
        var labels = names
        var kept = names.map(\.count)
        var widths = names.map(width)
        while widths.reduce(0, +) > room {
            // A cut leaves the first and the last character, so a name of
            // three has nothing to gain from one.
            guard let widest = labels.indices.filter({ kept[$0] > 2 && names[$0].count > 3 })
                .max(by: { widths[$0] < widths[$1] })
            else { break }
            kept[widest] -= 1
            labels[widest] = cut(names[widest], keeping: kept[widest])
            widths[widest] = width(labels[widest])
        }
        return labels
    }

    /// `name` with only `count` of its characters, half from each end (the
    /// odd one from the front) and no space beside the mark.
    static func cut(_ name: String, keeping count: Int) -> String {
        guard count < name.count else { return name }
        var head = name.prefix((count + 1) / 2)
        var tail = name.suffix(count / 2)
        while head.last?.isWhitespace == true { head.removeLast() }
        while tail.first?.isWhitespace == true { tail.removeFirst() }
        return "\(head)…\(tail)"
    }
}
