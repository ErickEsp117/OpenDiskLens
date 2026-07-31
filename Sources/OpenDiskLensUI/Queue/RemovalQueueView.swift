import SwiftUI
import AppKit
import OpenDiskLensCore

/// The basket, the confirmation, and the undo.
///
/// Deliberately a staging area rather than an instant delete: nothing leaves the
/// disk until the user has seen the list and the total together. The honest line
/// about the Trash stays visible, because "freed 3 GB" while the bytes are still
/// in the Trash is the lie every cleaner tells.
struct RemovalQueueView: View {
    @Bindable var state: AppState
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 0) {
            if state.queue.count == 0 {
                ContentUnavailableView(
                    "Nothing staged", systemImage: "trash",
                    description: Text("Select files in the Explorer or an app in Applications, "
                                      + "then add them here. Nothing is removed until you confirm."))
            } else {
                list
                Divider()
                footer
            }
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming) {
            Button(confirmButton, role: .destructive) {
                Task { await state.performRemoval() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private var list: some View {
        List {
            ForEach(state.queue.paths, id: \.self) { path in
                HStack(spacing: 8) {
                    Image(systemName: "doc.badge.minus").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text((path as NSString).lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                        Text((path as NSString).deletingLastPathComponent)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .help("Reveal in Finder")

                    Button {
                        state.dequeue(path: path)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove from queue")
                }
                .help(path)
            }
        }
    }

    /// Root-owned items, with the exact list shown *before* any password prompt.
    ///
    /// Deliberately a separate, opt-in step rather than part of the main Remove
    /// button: authenticating should be a decision about a known list of files,
    /// never a side effect of confirming something else.
    @ViewBuilder
    private var adminSection: some View {
        let preview = state.adminPreview

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").foregroundStyle(.orange)
                Text("\(preview.allowed.count) item\(preview.allowed.count == 1 ? "" : "s") "
                     + "owned by the system")
                    .font(.callout.weight(.medium))
                Spacer()
                if !preview.allowed.isEmpty {
                    Button("Remove with Password…") {
                        Task { await state.performAdminRemoval() }
                    }
                    .controlSize(.small)
                }
            }

            if !preview.allowed.isEmpty {
                // The whole list, not a summary: this is what the password authorizes.
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(preview.allowed, id: \.self) { path in
                        Text(path)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Text("These move to your Trash, so they stay recoverable. OpenDiskLens only ever "
                     + "moves files — it never deletes them permanently.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(state.adminRefusals, id: \.message) { refusal in
                Label(refusal.message, systemImage: "hand.raised.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if state.adminCancelled {
                Text("Cancelled — nothing was changed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.10), in: .rect(cornerRadius: 8))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.queue.requiresAdmin {
                adminSection
            }
            if state.queue.hasTrashlessVolume {
                warning("Some items are on a volume with no Trash. Those cannot be moved "
                        + "reversibly and are not removed.", .red)
            }
            if let last = state.lastTransaction, !last.moved.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Moved \(last.moved.count) item\(last.moved.count == 1 ? "" : "s") "
                         + "to the Trash.")
                        .font(.callout)
                    Button("Undo") { Task { await state.undoLastRemoval() } }
                        .buttonStyle(.link)
                    Spacer()
                }
            }
            if !state.removalFailures.isEmpty {
                warning("\(state.removalFailures.count) item(s) could not be moved: "
                        + state.removalFailures.prefix(2).map(\.message).joined(separator: "; "),
                        .red)
            }

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ByteFormat.string(state.queue.reclaimableBytes))
                        .font(.title2.weight(.semibold).monospacedDigit())
                    // The one sentence most cleaners omit.
                    Text("reclaimed once you empty the Trash")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Trash") {
                    if let trash = try? FileManager.default.url(
                        for: .trashDirectory, in: .userDomainMask, appropriateFor: nil,
                        create: false) {
                        NSWorkspace.shared.open(trash)
                    }
                }
                Button("Clear") { state.clearQueue() }
                Button("Move \(state.queue.count) to Trash") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.delete, modifiers: .command)
            }
        }
        .padding(12)
    }

    private func warning(_ text: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    private var confirmTitle: String {
        "Move \(state.queue.count) item\(state.queue.count == 1 ? "" : "s") to the Trash?"
    }
    private var confirmButton: String {
        "Move to Trash"
    }
    private var confirmMessage: String {
        "\(ByteFormat.string(state.queue.reclaimableBytes)) will be reclaimed once you empty "
        + "the Trash. You can put these items back from the Trash, or with Undo."
    }
}
