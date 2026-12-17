import SwiftUI

/// The menu bar item: a single compact template glyph (`exclamationmark.triangle.fill` when any
/// agent needs the user, otherwise `bolt.fill`).
struct MenuBarLabel: View {
    let model: AppModel

    private var readout: MenuBarReadout { model.readout }

    var body: some View {
        Image(systemName: readout.needsYou ? "exclamationmark.triangle.fill" : "bolt.fill")
            .font(.system(size: 14))
            .imageScale(.medium)
            .accessibilityLabel(readout.accessibilityLabel)
    }
}
