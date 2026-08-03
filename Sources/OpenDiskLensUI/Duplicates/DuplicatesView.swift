import SwiftUI
import AppKit
import OpenDiskLensCore

/// Byte-identical files, grouped, with the user choosing which copies go.
///
/// Nothing is ticked when the list appears. Which copy of an identical set is
/// "the original" is a guess, and safety invariant 4 says a guess is shown, never
/// pre-selected — the same rule that keeps low-confidence uninstall leftovers
/// unticked. The convenience button exists, but the user has to press it.
struct DuplicatesView: View {
    @Bindable var state: AppState

    @State private var checked: Set<String> = []
    /// What the footer quotes, cached.
    ///
    /// Walking every path in every group is O(the whole scan), and SwiftUI
    /// re-evaluates a computed property on every render. Measured on a real
    /// 48 908-group home-folder scan: computing this in the body left the pane
    /// unresponsive for ~15 s after 154 327 paths were ticked. Recomputed only
    /// when the selection actually changes.
    @State private var summary = DuplicateSelection.Summary()
    @State private var reclaimableIfOneKept: Int64 = 0
    @State private var isSelectingAll = false

    /// The single funnel for changing the selection, so the cache cannot go stale.
    private func setChecked(_ new: Set<String>, summary: DuplicateSelection.Summary? = nil) {
        checked = new
        // One pass, not three — see `DuplicateSelection.summary()`. Skipped
        // entirely when the caller already computed it off the main actor.
        self.summary = summary
            ?? DuplicateSelection(groups: state.duplicateGroups, chosen: new).summary()
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.isFindingDuplicates {
                searching
            } else if state.duplicateGroups.isEmpty {
                ContentUnavailableView(
                    "No duplicates found", systemImage: "checkmark.circle",
                    description: Text("Nothing in this scan has a byte-identical twin "
                                      + "above 4 KB. Hard links and files stored in iCloud "
                                      + "are not counted — neither is a second copy."))
            } else {
                header
                Divider()
                groupList
                Divider()
                footer
            }
        }
        .task { await state.findDuplicatesIfNeeded() }
        // A new set of groups describes a different scan; carrying a selection
        // across would stage paths the user picked from a tree that is gone.
        .onChange(of: state.duplicateGroups.count, initial: true) {
            checked.removeAll()
            summary = DuplicateSelection.Summary()
            reclaimableIfOneKept = state.duplicateGroups.reduce(Int64(0)) {
                $0 + $1.reclaimableBytes
            }
        }
    }

    // MARK: - Progress

    private var searching: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            if let progress = state.duplicateProgress, progress.candidates > 0 {
                Text("\(progress.stage) — \(progress.hashed) of \(progress.candidates)")
                    .font(.callout.monospacedDigit())
                Text("Only files that share an exact size are read at all.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Grouping files by size…").font(.callout)
            }
            Button("Stop") { state.cancelDuplicateSearch() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Header and footer

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(state.duplicateGroups.count) groups · "
                     + "\(ByteFormat.string(reclaimableIfOneKept)) reclaimable")
                    .font(.callout.weight(.semibold))
                Text("If one copy of each is kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Select all but the first copy") {
                Task {
                    isSelectingAll = true
                    let picked = await state.selectAllButFirstDuplicate()
                    setChecked(picked.chosen, summary: picked.summary)
                    isSelectingAll = false
                }
            }
            .help("The copy kept in each group is the first path alphabetically. "
                  + "That is arbitrary — review the list before removing anything.")
            .controlSize(.small)
            .disabled(isSelectingAll)
            Button("Clear selection") { setChecked([]) }
                .controlSize(.small)
                .disabled(checked.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        let losing = summary.groupsLosingEveryCopy
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ByteFormat.string(summary.bytes))
                    .font(.title3.weight(.semibold).monospacedDigit())
                Text("\(summary.count) cop\(summary.count == 1 ? "y" : "ies") selected")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if losing > 0 {
                Label("\(losing) group\(losing == 1 ? " has" : "s have") every copy "
                      + "selected — that content would be gone, not deduplicated.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
            Button("Add to Removal Queue") {
                state.enqueueDuplicates(chosen: checked)
                setChecked([])
            }
            .buttonStyle(.borderedProminent)
            .disabled(checked.isEmpty)
        }
        .padding(12)
    }

    // MARK: - Groups

    private var groupList: some View {
        List {
            ForEach(state.duplicateGroups) { group in
                Section {
                    ForEach(group.paths, id: \.self) { path in
                        copyRow(path: path)
                    }
                } header: {
                    HStack {
                        Text("\(group.paths.count) copies of \(ByteFormat.string(group.bytes))")
                        Spacer()
                        Text("\(ByteFormat.string(group.reclaimableBytes)) reclaimable")
                            .monospacedDigit()
                    }
                    .font(.caption)
                }
            }
        }
        .listStyle(.inset)
    }

    private func copyRow(path: String) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { checked.contains(path) },
                set: { on in
                    var next = checked
                    if on { next.insert(path) } else { next.remove(path) }
                    setChecked(next)
                }
            ))
            .labelsHidden()

            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent)
                    .lineLimit(1).truncationMode(.middle)
                Text(Self.folder(of: path))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer()
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
            } label: {
                Image(systemName: "arrow.right.circle")
            }
            .buttonStyle(.borderless)
            .help("Reveal in Finder")
        }
        .help(path)
    }

    private static func folder(of path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        return parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
    }
}
