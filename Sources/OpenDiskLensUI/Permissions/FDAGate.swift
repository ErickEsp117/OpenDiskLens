import SwiftUI
import AppKit
import OpenDiskLensCore

/// Banner shown when OpenDiskLens cannot read the whole disk.
///
/// Deliberately not a modal wall: the app stays fully usable without Full Disk
/// Access, it just tells you — with a number — how much it cannot see. A cleaner
/// that blocks you until you hand over total filesystem access has the incentive
/// backwards.
struct FDAGate: View {
    let status: FullDiskAccessStatus
    /// Folders a completed scan could not read, so the cost is concrete.
    var deniedCount: Int = 0
    var onRecheck: () -> Void

    @State private var showedFallback = false

    var body: some View {
        if status != .granted {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "lock.trianglebadge.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(.orange)

                VStack(alignment: .leading, spacing: 4) {
                    Text(headline)
                        .font(.callout.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if showedFallback {
                        Text(FullDiskAccess.manualInstructions)
                            .font(.caption)
                            .textSelection(.enabled)
                            .padding(.top, 2)
                    }
                }

                Spacer(minLength: 8)

                VStack(spacing: 6) {
                    if status == .denied {
                        Button("Open Settings") { openSettings() }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Re-check", action: onRecheck)
                        .buttonStyle(.bordered)
                }
            }
            .padding(12)
            .background(.orange.opacity(0.10), in: .rect(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.orange.opacity(0.35))
            )
        }
    }

    private var headline: String {
        switch status {
        case .granted: "Full disk access granted"
        case .denied: "Some of your disk is invisible to OpenDiskLens"
        case .notBundled:
            "Running without a bundle identity"
        }
    }

    private var detail: String {
        switch status {
        case .granted:
            return ""
        case .denied:
            var s = "Without Full Disk Access, folders like Mail, Messages and your Photos library "
                + "are unreadable, so totals here understate what is really on disk."
            if let summary = FullDiskAccess.deniedSummary(count: deniedCount) {
                s += " " + summary
            }
            return s
        case .notBundled:
            // Worth stating plainly: macOS cannot grant TCC to a bare binary at
            // all, so no amount of clicking in Settings would fix this.
            return "macOS can only grant Full Disk Access to an app bundle. "
                + "Launch OpenDiskLens.app instead of the raw executable."
        }
    }

    /// The Settings URL scheme is undocumented and its anchors have changed
    /// between releases, so a failure to open is expected rather than
    /// exceptional — fall back to telling the user where to click.
    private func openSettings() {
        guard let url = FullDiskAccess.settingsURL,
              NSWorkspace.shared.open(url) else {
            showedFallback = true
            return
        }
    }
}
