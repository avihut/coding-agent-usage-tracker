import Foundation
import Testing

@testable import UsageCore

/// Logos are optional: whatever is wrong with one, its agent draws the
/// character it always had. The files here are invented shapes.
@Suite("Provider logos")
struct ProviderLogoTests {
    /// A folder like `Support/Logos`, gone with the test.
    final class Shelf {
        let root = FileManager.default.temporaryDirectory.appending(path: "logos-\(UUID().uuidString)")

        deinit { try? FileManager.default.removeItem(at: root) }

        static let square = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8"><path d="M0 0h8v8H0z"/></svg>"#

        func put(_ text: String, _ name: String, of provider: String) throws {
            let folder = root.appending(path: provider)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appending(path: name))
        }

        func remove(_ path: String) throws {
            try FileManager.default.removeItem(at: root.appending(path: path))
        }

        func reads(_ logo: ProviderLogo, of provider: String) -> Bool {
            ProviderLogo.read(logo.windows, of: provider, in: root) != nil
        }
    }

    private static let pair = ProviderLogo(windows: .init(light: "on-light.svg", dark: "on-dark.svg"))
    private static let single = ProviderLogo(windows: .init(light: "logo.svg", dark: "logo.svg"))

    /// What `Support/Logos` and the providers say about each other that isn't
    /// so: declared without a usable file, or a file nobody declares.
    static func mismatches(_ declared: [String: ProviderLogo], in root: URL) -> [String] {
        let names = Set(declared.flatMap { id, logo in
            [logo.windows.light, logo.windows.dark].map { "\(id)/\($0)" }
        })
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let there = Set(folders.flatMap { folder in
            // Files beside the folders are about all logos, not one of them.
            ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)) ?? [])
                .map { "\(folder)/\($0)" }
        })
        let unusable = names.intersection(there).filter {
            (try? Data(contentsOf: root.appending(path: $0))).map(ProviderLogo.isUsable) != true
        }
        return names.subtracting(there).map { "declared, no file: \($0)" }.sorted()
            + there.subtracting(names).map { "a file nobody declares: \($0)" }.sorted()
            + unusable.map { "macOS wouldn't draw it right: \($0)" }.sorted()
    }

    @Test("a logo is there with both its files, and one file may serve both")
    func whole() throws {
        let shelf = Shelf()
        try shelf.put(Shelf.square, "on-light.svg", of: "a")
        #expect(!shelf.reads(Self.pair, of: "a"))
        try shelf.put(Shelf.square + "\n", "on-dark.svg", of: "a")
        let read = try #require(ProviderLogo.read(Self.pair.windows, of: "a", in: shelf.root))
        #expect(read.light == Data(Shelf.square.utf8) && read.dark == Data((Shelf.square + "\n").utf8))
        try shelf.put(Shelf.square, "logo.svg", of: "b")
        #expect(shelf.reads(Self.single, of: "b"))
    }

    @Test("no folder, a missing, empty or broken file, or one with a filter effect: no logo", arguments: [
        nil, "", "not a picture",
        #"<svg><filter id="f"><feGaussianBlur stdDeviation="9"/></filter><path filter="url(#f)"/></svg>"#,
        #"<svg><path style="FILTER: blur(2px)"/></svg>"#,
    ] as [String?])
    func unusable(text: String?) throws {
        let shelf = Shelf()
        #expect(!shelf.reads(Self.pair, of: "a"))
        try shelf.put(Shelf.square, "on-light.svg", of: "a")
        if let text { try shelf.put(text, "on-dark.svg", of: "a") }
        #expect(!shelf.reads(Self.pair, of: "a"))
    }

    @Test("what the providers declare and what the repo holds are the same files")
    func repo() {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Support/Logos")
        var declared: [String: ProviderLogo] = [:]
        for provider in HarnessResolution.standardProviders() { declared[provider.id] = provider.logo }
        #expect(Self.mismatches(declared, in: root) == [])
    }

    @Test("taking one logo out: its folder and its line, and the others stay")
    func takingOneOut() throws {
        let shelf = Shelf()
        try shelf.put("not a logo", "README.md", of: ".")
        try shelf.put(Shelf.square, "on-light.svg", of: "a")
        try shelf.put(Shelf.square, "on-dark.svg", of: "a")
        try shelf.put(Shelf.square, "logo.svg", of: "b")
        var declared = ["a": Self.pair, "b": Self.single]
        #expect(Self.mismatches(declared, in: shelf.root) == [])
        // Half of it is found, whichever half.
        declared["a"] = nil
        #expect(Self.mismatches(declared, in: shelf.root)
            == ["a file nobody declares: a/on-dark.svg", "a file nobody declares: a/on-light.svg"])
        try shelf.remove("a")
        #expect(Self.mismatches(declared, in: shelf.root) == [])
        #expect(!shelf.reads(Self.pair, of: "a") && shelf.reads(Self.single, of: "b"))
        declared["a"] = Self.pair
        #expect(Self.mismatches(declared, in: shelf.root)
            == ["declared, no file: a/on-dark.svg", "declared, no file: a/on-light.svg"])
        try shelf.remove("b")
        #expect(Self.mismatches(["b": Self.single], in: shelf.root) == ["declared, no file: b/logo.svg"])
    }

    @Test("the character stays with every provider, logo or not")
    func character() {
        for provider in HarnessResolution.standardProviders() {
            #expect(provider.menuBarGlyph.count == 1)
        }
    }
}
