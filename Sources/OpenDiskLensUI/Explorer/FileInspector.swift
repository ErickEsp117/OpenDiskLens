import SwiftUI
import AppKit
import QuickLookThumbnailing
import OpenDiskLensCore

/// Everything known about one item, opened by double-clicking it.
///
/// The list answers "how big"; this answers "what is it, and can I delete it".
/// It deliberately leads with the two sizes and the sentence explaining why they
/// differ — that gap is the single most confusing thing a disk tool shows, and
/// leaving it unexplained is what makes people distrust the numbers.
struct FileInspector: View {
    let path: String
    /// Subtree size from the scan. `stat` cannot know a folder's total, so for
    /// directories the measured value is passed in.
    var scannedOnDisk: Int64?
    var scannedItems: Int32?
    var onTrash: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var details: FileDetails?
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if let details {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        sizeSection(details)
                        if let note = details.sizeExplanation { explanation(note) }
                        if let note = details.reclaimNote { explanation(note, warning: true) }
                        flagsSection(details)
                        factsSection(details)
                    }
                    .padding(20)
                }
            } else {
                ContentUnavailableView("Item not found", systemImage: "questionmark.folder",
                                       description: Text("It may have been moved or deleted "
                                                         + "since the last scan."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            footer
        }
        .frame(width: 520, height: 560)
        .task(id: path) {
            details = FileDetails.read(path: path)
            await loadThumbnail()
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
                }
            }
            .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 3) {
                Text((path as NSString).lastPathComponent)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let details {
                    Text(details.kind).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(20)
    }

    private func sizeSection(_ d: FileDetails) -> some View {
        // Directories: stat reports the folder entry, not its contents, so the
        // measured subtree total from the scan is the honest number.
        let disk = d.isDirectory ? (scannedOnDisk ?? d.onDisk) : d.onDisk

        return HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 2) {
                Text("On disk").font(.caption).foregroundStyle(.secondary)
                Text(ByteFormat.string(disk))
                    .font(.title2.weight(.semibold).monospacedDigit())
            }
            if !d.isDirectory {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Contents").font(.caption).foregroundStyle(.secondary)
                    Text(ByteFormat.string(d.logical))
                        .font(.title2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if d.isDirectory, let items = scannedItems {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Files inside").font(.caption).foregroundStyle(.secondary)
                    Text(items.formatted())
                        .font(.title2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private func explanation(_ text: String, warning: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(warning ? .orange : .secondary)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background((warning ? Color.orange : Color.secondary).opacity(0.10),
                    in: .rect(cornerRadius: 8))
    }

    @ViewBuilder
    private func flagsSection(_ d: FileDetails) -> some View {
        let flags: [(String, String, Color)] = [
            d.isDataless ? ("icloud", "In iCloud", .blue) : nil,
            d.isCompressed ? ("archivebox", "Compressed", .purple) : nil,
            d.isSIPProtected ? ("lock.shield", "Protected by macOS", .red) : nil,
            d.isImmutable ? ("lock", "Locked", .orange) : nil,
            d.linkCount > 1 ? ("link", "\(d.linkCount) hard links", .teal) : nil,
            d.isSymlink ? ("arrow.turn.up.right", "Alias", .gray) : nil,
        ].compactMap { $0 }

        if !flags.isEmpty {
            HStack(spacing: 8) {
                ForEach(flags, id: \.1) { symbol, label, color in
                    Label(label, systemImage: symbol)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(color.opacity(0.18), in: .capsule)
                }
            }
        }
    }

    private func factsSection(_ d: FileDetails) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            row("Where", (path as NSString).deletingLastPathComponent, selectable: true)
            if let target = d.symlinkTarget { row("Points to", target, selectable: true) }
            if let created = d.created { row("Created", Self.format(created)) }
            if let modified = d.modified { row("Modified", Self.format(modified)) }
            if let accessed = d.accessed {
                // Said plainly: atime is moved by Spotlight and backups, so it is a
                // hint about use, not evidence of it.
                row("Last opened", Self.format(accessed) + "  (approximate)")
            }
            row("Permissions", "\(d.permissions)   \(d.owner ?? "?"):\(d.group ?? "?")")
        }
        .font(.callout)
    }

    private func row(_ label: String, _ value: String, selectable: Bool = false) -> some View {
        // The two selectability values are distinct types, so a ternary between
        // them does not typecheck — branch on the whole modifier instead.
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            Group {
                if selectable {
                    Text(value).textSelection(.enabled)
                } else {
                    Text(value)
                }
            }
            .lineLimit(2)
            .truncationMode(.middle)
        }
    }

    private var footer: some View {
        HStack {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
            Spacer()
            Button("Move to Trash", role: .destructive) {
                onTrash()
                dismiss()
            }
            .disabled(details?.isSIPProtected == true)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
    }

    // MARK: - Thumbnail

    /// A real preview when one is cheap, the file icon otherwise.
    ///
    /// Never for a dataless file: generating its thumbnail would pull the whole
    /// thing down from iCloud, which is the opposite of what a disk tool is for.
    private func loadThumbnail() async {
        guard let d = details, !d.isDataless, !d.isDirectory, !d.isSymlink else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(filePath: path), size: CGSize(width: 104, height: 104),
            scale: 2, representationTypes: .thumbnail)
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            thumbnail = rep.nsImage
        }
    }

    private static func format(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
