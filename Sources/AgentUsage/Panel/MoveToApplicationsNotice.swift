import SwiftUI
import UsageCore

/// Shown while the app runs from its disk image or from Downloads
/// (`BundleLocation`): the meters work there, but nothing that has to outlive
/// this launch does — no background engine, no launch at login, no updates.
struct MoveToApplicationsNotice: View {
    /// Where a bundle runs from can't change under it.
    static let isNeeded = BundleLocation.isTemporary(Bundle.main.bundleURL)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Move \(AppIdentity.displayName) to Applications")
                .font(.callout.weight(.semibold))
            Text("Quit it, drag it to your Applications folder and open it there. Until then it can't keep metering in the background, launch at login or update itself.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
