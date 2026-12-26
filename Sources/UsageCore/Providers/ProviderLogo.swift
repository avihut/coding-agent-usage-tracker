import Foundation

/// A vendor's own logo, as the names of its files under
/// `Support/Logos/<provider id>/` (in the app: `Contents/Resources/Logos`).
/// The files are the vendor's, byte for byte: scaled as a whole, never
/// recoloured, faded or cut. A provider without one keeps its `menuBarGlyph`,
/// and so does one whose files can't be used, so taking a logo out is only
/// deleting its folder and its `logo` line.
public struct ProviderLogo: Sendable, Equatable {
    /// One file for a light ground and one for a dark one; the same name
    /// twice where one file serves both.
    public struct Files: Sendable, Equatable {
        public let light: String
        public let dark: String

        public init(light: String, dark: String) {
            self.light = light
            self.dark = dark
        }
    }

    /// The folder in the app bundle's resources.
    public static let folderName = "Logos"

    /// What the panel and the windows draw.
    public let windows: Files

    public init(windows: Files) {
        self.windows = windows
    }

    /// Both files' bytes, or nil: a logo in light windows and a character in
    /// dark ones would read as two agents.
    public static func read(
        _ files: Files, of providerID: String, in root: URL
    ) -> (light: Data, dark: Data)? {
        let folder = root.appending(path: providerID)
        guard let light = try? Data(contentsOf: folder.appending(path: files.light)), isUsable(light),
              let dark = try? Data(contentsOf: folder.appending(path: files.dark)), isUsable(dark)
        else { return nil }
        return (light, dark)
    }

    /// What macOS leaves out of an SVG or draws differently, without a word
    /// (compared with a browser on macOS 27.3): a blur becomes hard patches,
    /// a blended colour a plain one.
    private static let misdrawn =
        #"filter|mask-type\W*alpha|mix-blend-mode|paint-order|@media|<(pattern|marker|symbol|foreignObject)"#

    /// An SVG that macOS draws as its vendor means it: an altered logo is
    /// worse than none. Without a `viewBox` macOS cuts the picture to its ink,
    /// and the logo would be drawn too large.
    public static func isUsable(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        return text.contains("<svg") && text.contains("viewBox=")
            && text.range(of: misdrawn, options: [.regularExpression, .caseInsensitive]) == nil
    }
}
