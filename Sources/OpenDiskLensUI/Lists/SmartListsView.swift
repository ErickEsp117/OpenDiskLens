import SwiftUI
import AppKit
import OpenDiskLensCore

/// "Biggest Files" and "By Kind".
///
/// Both are derived from the tree already in memory, so switching panes costs no
/// filesystem work. The lists are computed once per scan into `@State` rather than
/// per render, because a top-N pass over 1.6M nodes is cheap but not free.
struct SmartListsView: View {
    @Bindable var state: AppState
    let mode: Mode

    enum Mode { case biggestFiles, byKind }

    @State private var entries: [SmartListEntry] = []
    @State private var kinds: [KindSummary] = []
    @State private var selectedKind: FileKind?
    @State private var staleOnly = false
    @State private var selection = Set<Int32>()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch mode {
            case .biggestFiles:
                fileTable
            case .byKind:
                if let kind = selectedKind {
                    fileTable
                        .safeAreaInset(edge: .top) { kindBreadcrumb(kind) }
                } else {
                    kindGrid
                }
            }
        }
        .task(id: taskKey) { recompute() }
    }

    /// Recomputes when the scan changes, or when a filter that alters the query does.
    private var taskKey: String {
        "\(state.result?.rootPath ?? "")-\(state.result?.arena.count ?? 0)-\(mode == .byKind ? 1 : 0)-\(selectedKind?.rawValue ?? "")-\(staleOnly)"
    }

    private func recompute() {
        guard let result = state.result else {
            entries = []; kinds = []
            return
        }
        let lists = SmartLists(result)
        switch mode {
        case .biggestFiles:
            entries = staleOnly
                ? lists.notAccessedIn(days: 365, limit: 300)
                : lists.biggestFiles(limit: 300)
        case .byKind:
            kinds = lists.byKind()
            entries = selectedKind.map { lists.files(ofKind: $0, limit: 300) } ?? []
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            if mode == .biggestFiles {
                Toggle("Only files not read in a year", isOn: $staleOnly)
                    .toggleStyle(.checkbox)
                    .help("Access time is a hint: indexing and backups touch it too.")
            }
            Spacer()
            if !selection.isEmpty {
                Text("\(selection.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Add to Removal Queue") { enqueueSelected() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func kindBreadcrumb(_ kind: FileKind) -> some View {
        HStack(spacing: 6) {
            Button {
                selectedKind = nil
                selection.removeAll()
            } label: {
                Label("All kinds", systemImage: "chevron.left")
            }
            .buttonStyle(.link)
            Text("·").foregroundStyle(.tertiary)
            Label(kind.title, systemImage: kind.symbol).font(.callout.weight(.medium))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    // MARK: - Kind overview

    private var kindGrid: some View {
        let total = max(kinds.reduce(Int64(0)) { $0 + $1.bytes }, 1)
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(kinds) { summary in
                    Button {
                        selectedKind = summary.kind
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: summary.kind.symbol)
                                    .foregroundStyle(.tint)
                                Text(summary.kind.title).font(.callout.weight(.semibold))
                                Spacer()
                            }
                            Text(ByteFormat.string(summary.bytes))
                                .font(.title3.monospacedDigit())
                            Text("\(summary.count) files")
                                .font(.caption).foregroundStyle(.secondary)
                            ProgressView(value: Double(summary.bytes) / Double(total))
                                .progressViewStyle(.linear)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
    }

    // MARK: - File table

    private struct Row: Identifiable, Hashable {
        let id: Int32
        let entry: SmartListEntry
    }

    private var fileTable: some View {
        let rows = entries.map { Row(id: $0.node, entry: $0) }
        return Table(rows, selection: $selection) {
            TableColumn("Size") { row in
                Text(ByteFormat.string(row.entry.onDisk)).monospacedDigit()
            }
            .width(90)
            TableColumn("Name") { row in
                Text(row.entry.name).lineLimit(1).truncationMode(.middle)
            }
            TableColumn("Last read") { row in
                Text(row.entry.accessed.map(Self.relative) ?? "—")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .width(110)
            TableColumn("Where") { row in
                Text(Self.folder(of: row.entry.path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .tableStyle(.inset)
        .contextMenu(forSelectionType: Int32.self) { selected in
            Button("Add to Removal Queue") { enqueue(nodes: selected) }
            Button("Reveal in Finder") { reveal(nodes: selected) }
        }
    }

    // MARK: - Actions

    private func enqueueSelected() { enqueue(nodes: selection) }

    private func enqueue(nodes: Set<Int32>) {
        let items = entries
            .filter { nodes.contains($0.node) }
            .map { RemovalItem(path: $0.path, onDisk: $0.onDisk) }
        guard !items.isEmpty else { return }
        state.enqueue(items)
        selection.removeAll()
    }

    private func reveal(nodes: Set<Int32>) {
        let urls = entries.filter { nodes.contains($0.node) }.map { URL(filePath: $0.path) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - Formatting

    private static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private static func folder(of path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        return parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
    }
}
