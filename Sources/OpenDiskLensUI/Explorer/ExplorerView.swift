import SwiftUI
import AppKit
import OpenDiskLensCore

/// Breadcrumb + sunburst + size-ordered list of the current folder.
///
/// The chart orients you; the list is where the work happens. Deliberately shows
/// only the current directory's children rather than a full 1.6M-row outline —
/// that keeps navigation instant and matches how deletion actually gets done.
struct ExplorerView: View {
    @Bindable var state: AppState
    @State private var hoveredArc: SunburstArc?
    @State private var viewMode: ViewMode = .folder
    @State private var confirmingDirectTrash = false
    /// The item whose inspector is open. Nil when closed.
    @State private var inspecting: Int32?

    /// Two ways to read the same tree.
    ///
    /// The folder view is the default because that is where deletion actually
    /// happens — a flat list ordered by size. The tree is for following a single
    /// branch all the way down without losing your place.
    enum ViewMode: Hashable { case folder, tree }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumbBar

            directTrashResult

            Divider()

            if let result = state.result {
                // HStack, not HSplitView.
                //
                // HSplitView is NSSplitView-backed and sizes itself from its
                // children's IDEAL heights rather than compressing them to the
                // space available. A Table's ideal height is rowCount x rowHeight,
                // so the whole hierarchy grew past the window and was anchored to
                // its bottom: the breadcrumb and the sidebar's items were pushed
                // off the top and the table showed its last rows. An HStack
                // distributes the height it is given, which is what we want.
                HStack(spacing: 0) {
                    VStack(spacing: 6) {
                        SunburstView(
                            arena: result.arena,
                            root: state.currentNode,
                            onDrill: { state.enter($0) },
                            onHover: { hoveredArc = $0 })

                        // The chart's caption is the only place a hovered ring is
                        // named, so it is read constantly — at .caption it was too
                        // small for that job. The name carries full contrast and
                        // the size sits beside it in secondary.
                        Group {
                            if let arc = hoveredArc {
                                HStack(spacing: 8) {
                                    Text(arc.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(ByteFormat.string(arc.bytes))
                                        .font(.body.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Text("Hover a ring to inspect · click to open")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)

                    Divider()

                    VStack(spacing: 0) {
                        Picker("", selection: $viewMode) {
                            Text("This Folder").tag(ViewMode.folder)
                            Text("Whole Tree").tag(ViewMode.tree)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)

                        switch viewMode {
                        case .folder:
                            childList(result)
                        case .tree:
                            OutlineTree(
                                result: result,
                                selection: $state.selection,
                                onOpen: { state.enter($0) })
                        }
                    }
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                }
                // The split view fills what the window gives it; its children
                // scroll internally instead of growing the layout.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .background(directTrashConfirmation)
        .sheet(item: Binding(
            get: { inspecting.map(InspectTarget.init) },
            set: { inspecting = $0?.node }
        )) { target in
            FileInspector(
                path: state.absolutePath(target.node),
                scannedOnDisk: state.result?.arena.onDisk(target.node),
                scannedItems: state.result.map { $0.arena.fileCount(target.node) },
                onTrash: {
                    state.selection = [target.node]
                    confirmingDirectTrash = true
                })
        }
        // The menu command cannot present a sheet itself, so it flips a flag here.
        .onChange(of: state.directTrashRequested) { _, requested in
            if requested {
                confirmingDirectTrash = true
                state.directTrashRequested = false
            }
        }
    }

    /// Names the number before it happens, and offers Undo after.
    ///
    /// The confirmation exists because one step should not mean no warning; the
    /// Undo exists because the items went to the Trash, not into a void.
    private var directTrashConfirmation: some View {
        let summary = state.selectionSummary
        return EmptyView()
            .confirmationDialog(
                "Move \(summary.count) item\(summary.count == 1 ? "" : "s") to the Trash?",
                isPresented: $confirmingDirectTrash, titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive) {
                    Task { await state.trashSelection() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(ByteFormat.string(summary.bytes)) will be moved to the Trash. "
                     + "You can put it back from there, or with Undo.")
            }
    }

    @ViewBuilder
    private var directTrashResult: some View {
        if let last = state.lastDirectRemoval, last.count > 0 {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Moved \(last.count) item\(last.count == 1 ? "" : "s") "
                     + "— \(ByteFormat.string(last.bytes)) — to the Trash")
                    .font(.callout)
                Spacer()
                Button("Undo") {
                    Task {
                        await state.undoLastRemoval()
                        state.lastDirectRemoval = nil
                    }
                }
                Button("Open Trash") {
                    NSWorkspace.shared.open(URL(filePath: NSHomeDirectory() + "/.Trash"))
                }
                Button("Dismiss") { state.lastDirectRemoval = nil }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.green.opacity(0.12))
        }
    }

    private var breadcrumbBar: some View {
        HStack(spacing: 4) {
            Button {
                state.goUp()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(state.location.isEmpty)
            .help("Go up (⌘↑)")

            Button(state.displayName(0)) { state.goToRoot() }
                .buttonStyle(.link)

            ForEach(Array(state.breadcrumb.enumerated()), id: \.offset) { index, crumb in
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button(crumb.name) { state.goToBreadcrumb(index: index) }
                    .buttonStyle(.link)
            }

            Spacer()

            if let r = state.result {
                Text("\(ByteFormat.string(r.arena.onDisk(state.currentNode)))")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .lineLimit(1)
        // An explicit background: without it the bar is transparent and reads as
        // empty space against the window, which is how it went unnoticed.
        .background(.bar)
    }

    /// `sheet(item:)` needs an Identifiable; a bare node index is not one.
    private struct InspectTarget: Identifiable {
        let node: Int32
        var id: Int32 { node }
        init(_ node: Int32) { self.node = node }
    }

    /// `Table` needs `Identifiable` rows, and a bare node index is not. Wrapping
    /// keeps the arena index as the identity so selection stays a set of indices.
    private struct Row: Identifiable, Hashable {
        let id: Int32
    }

    private func childList(_ result: ScanResult) -> some View {
        let rows = state.currentChildren.map(Row.init)
        let parentBytes = max(result.arena.onDisk(state.currentNode), 1)

        return Table(rows, selection: $state.selection) {
            TableColumn("Name") { row in
                let isDir = result.arena.isDirectory(row.id)
                HStack(spacing: 6) {
                    Image(systemName: isDir ? "folder.fill" : "doc")
                        .foregroundStyle(isDir ? AnyShapeStyle(.tint)
                                               : AnyShapeStyle(.secondary))
                    Text(result.arena.name(row.id))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            TableColumn("Size") { row in
                Text(ByteFormat.string(result.arena.onDisk(row.id)))
                    .monospacedDigit()
            }
            .width(90)
            TableColumn("Share") { row in
                let share = Double(result.arena.onDisk(row.id)) / Double(parentBytes)
                HStack(spacing: 6) {
                    ProgressView(value: share)
                        .progressViewStyle(.linear)
                        .frame(width: 54)
                    Text(String(format: "%.1f%%", share * 100))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .width(110)
            TableColumn("Items") { row in
                Text(result.arena.isDirectory(row.id)
                     ? "\(result.arena.fileCount(row.id))" : "—")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .width(60)
        }
        .tableStyle(.inset)
        .contextMenu(forSelectionType: Int32.self) { selected in
            // One step, right where the file is. Staging exists for building a
            // batch across folders; it should not be the toll for deleting the
            // thing you are looking at.
            Button("Move to Trash") {
                state.selection = selected
                confirmingDirectTrash = true
            }
            Divider()
            Button("Add to Removal Queue") {
                state.selection = selected
                state.enqueueSelection()
            }
            Divider()
            Button("Get Info") {
                if let first = selected.first { inspecting = first }
            }
            Divider()
            Button("Reveal in Finder") { revealInFinder(selected) }
            Button("Copy Path") { copyPaths(selected) }
        } primaryAction: { selected in
            // Double-click means "open this". For a folder that is navigation; for
            // a file there was nothing to open, so it silently did nothing.
            guard let first = selected.first else { return }
            if result.arena.isDirectory(first) {
                state.enter(first)
            } else {
                inspecting = first
            }
        }
    }

    private func revealInFinder(_ nodes: Set<Int32>) {
        let urls = nodes.map { URL(filePath: state.absolutePath($0)) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func copyPaths(_ nodes: Set<Int32>) {
        let text = nodes.map { state.absolutePath($0) }.sorted().joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
