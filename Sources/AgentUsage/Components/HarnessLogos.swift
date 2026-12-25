import AppKit
import UsageCore

/// The vendors' logos this app carries, read once from its own bundle. Looked
/// up by provider id, because a digest names a harness by id and carries no
/// picture. Nil means today's character, whatever the reason: no logo
/// declared, no folder, a file missing or not drawn right by macOS.
@MainActor
enum HarnessLogos {
    private static let loaded: [String: (light: NSImage, dark: NSImage)] = {
        guard let root = Bundle.main.resourceURL?.appending(path: ProviderLogo.folderName) else { return [:] }
        var logos: [String: (light: NSImage, dark: NSImage)] = [:]
        for provider in HarnessResolution.standardProviders() {
            guard let files = provider.logo?.windows,
                  let data = ProviderLogo.read(files, of: provider.id, in: root),
                  let light = NSImage(data: data.light), light.isValid, light.size.height > 0,
                  let dark = NSImage(data: data.dark), dark.isValid, dark.size.height > 0
            else { continue }
            logos[provider.id] = (light, dark)
        }
        return logos
    }()

    static func has(_ providerID: String) -> Bool { loaded[providerID] != nil }

    /// The logo in a square of `side` points, scaled as a whole.
    static func image(of providerID: String, side: CGFloat, onDark: Bool) -> NSImage? {
        guard let logo = loaded[providerID].map({ onDark ? $0.dark : $0.light }) else { return nil }
        let scale = side / max(logo.size.width, logo.size.height)
        let size = NSSize(width: logo.size.width * scale, height: logo.size.height * scale)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            logo.draw(in: NSRect(
                x: (side - size.width) / 2, y: (side - size.height) / 2,
                width: size.width, height: size.height))
            return true
        }
    }
}
