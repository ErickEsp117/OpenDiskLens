import SwiftUI
import AppKit
import OpenDiskLensCore

/// Build output and package caches, grouped by the project that produced them.
///
/// The pane exists because on a working developer's Mac this is where the disk
/// actually went, and because all of it comes back — a rebuild or an install.
/// What it will not do is decide for you: nothing is ticked when the list
/// appears, and there is no button that cleans everything. "One-click smart
/// cleanup" is on this project's permanently-out-of-scope list, and the honest
/// version of this feature is a pane that shows you what it found and what each
/// row costs to get back.
struct DeveloperView: View {
    @Bindable var state: AppState

    @State private var checked: Set<String> = []
    /// Cached for the same measured reason as the Duplicates pane: walking every
    /// artifact of every project on each render made that footer unresponsive.
    @State private var summary = DevSelection.Summary()
    @State private var threshold = 0

    /// Filter thresholds in days. 0 shows everything.
    private static let thresholds: [(label: String, days: Int)] = [
        ("All", 0), ("30d+", 30), ("90d+", 90), ("180d+", 180),
    ]

    private var visibleProjects: [DevProject] {
        guard threshold > 0 else { return state.devProjects }
        // A project with no reported timestamp is left out of an age filter
        // rather than assumed old — "we could not tell" is not "safe to delete".
        return state.devProjects.filter { ($0.sourceAgeInDays() ?? -1) >= threshold }
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.isLoadingDevArtifacts {
                ProgressView("Looking for build output and package caches…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.devProjects.isEmpty && state.devCaches.isEmpty {
                ContentUnavailableView(
                    "No developer artifacts here", systemImage: "hammer",
                    description: Text("Nothing in this scan looks like build output or a "
                                      + "package cache. A folder is only listed when a "
                                      + "manifest next to it proves a tool wrote it."))
            } else {
                header
                Divider()
                list
                Divider()
                footer
            }
        }
        .task { await state.loadDevArtifactsIfNeeded() }
        .onChange(of: state.devProjects.count, initial: true) { setChecked([]) }
    }

    /// The single funnel for changing the selection, so the cache cannot go stale.
    private func setChecked(_ new: Set<String>) {
        checked = new
        summary = DevSelection(projects: state.devProjects, chosen: new).summary()
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(state.devProjects.count) projects · "
                     + "\(ByteFormat.string(state.devProjects.reduce(Int64(0)) { $0 + $1.bytes })) "
                     + "regenerable")
                    .font(.callout.weight(.semibold))
                Text("Ages are the last edit to the project's own source — a git fetch "
                     + "does not count.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()

            Picker("", selection: $threshold) {
                ForEach(Self.thresholds, id: \.days) { Text($0.label).tag($0.days) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .help("Filters by how long since you last edited the project's source.")

            if threshold > 0 {
                Button("Select these") {
                    setChecked(DevSelection.artifacts(
                        inProjectsUntouchedFor: threshold, among: state.devProjects))
                }
                .controlSize(.small)
                .help("Ticks every artifact in the projects shown. Nothing is removed "
                      + "until you stage it and confirm.")
            }
            Button("Clear") { setChecked([]) }
                .controlSize(.small)
                .disabled(checked.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - List

    private var list: some View {
        List {
            ForEach(visibleProjects) { project in
                Section {
                    ForEach(project.artifacts) { artifact in
                        artifactRow(artifact, in: project)
                    }
                } header: {
                    projectHeader(project)
                }
                .headerProminence(.increased)
            }

            if !state.devCaches.isEmpty {
                Section {
                    ForEach(state.devCaches) { cache in cacheRow(cache) }
                } header: {
                    HStack(spacing: 8) {
                        Image(systemName: "shippingbox.fill").foregroundStyle(.purple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Shared tool caches").font(.body.weight(.semibold))
                            // Said out loud, because it is the difference between
                            // slowing one project down and slowing all of them down.
                            Text("Removing these slows the next build of every project, "
                                 + "not just one")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ByteFormat.string(state.devCaches.reduce(Int64(0)) { $0 + $1.bytes }))
                            .font(.callout.weight(.semibold).monospacedDigit())
                    }
                    .padding(.vertical, 6)
                }
                .headerProminence(.increased)
            }
        }
        .listStyle(.inset)
    }

    /// A project's heading.
    ///
    /// Deliberately a size above the rows beneath it. At 273 projects the list is
    /// read by scanning for a boundary, and a heading set in the same caption size
    /// as an artifact's subtitle gives the eye nothing to catch on. The parent
    /// folder is on its own line because project names repeat — several `web`,
    /// several `app` — and the name alone does not say which one this is.
    private func projectHeader(_ project: DevProject) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.fill")
                .foregroundStyle(.tint)
                .imageScale(.large)

            VStack(alignment: .leading, spacing: 1) {
                Text(project.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(Self.parentFolder(of: project.path))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }

            ageBadge(project)
            Spacer()
            Text(ByteFormat.string(project.bytes))
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.vertical, 6)
        .help(project.path)
    }

    /// The age, as a pill so it can be scanned down a long list.
    ///
    /// Amber past the 90-day mark is a fact about the calendar, not a verdict:
    /// the label still says "since edited", because how long ago you touched
    /// something is evidence for your decision and never the decision itself.
    private func ageBadge(_ project: DevProject) -> some View {
        let days = project.sourceAgeInDays()
        let colour: Color = switch days {
        case .some(let d) where d >= 90: .orange
        case .some: .secondary
        case nil: .secondary
        }
        return Text(ageText(days))
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(colour.opacity(0.15), in: .capsule)
            .foregroundStyle(colour)
    }

    private func artifactRow(_ artifact: DevArtifact, in project: DevProject) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { checked.contains(artifact.path) },
                set: { on in
                    var next = checked
                    if on { next.insert(artifact.path) } else { next.remove(artifact.path) }
                    setChecked(next)
                }
            ))
            .labelsHidden()

            VStack(alignment: .leading, spacing: 1) {
                Text(artifact.kind.directoryName).lineLimit(1)
                HStack(spacing: 6) {
                    Text(artifact.kind.tool).font(.caption).foregroundStyle(.secondary)
                    Self.costBadge(artifact.kind.cost)
                    // A project can hold several folders of the same name in
                    // different sub-directories; without the location they are
                    // three identical rows.
                    if let where_ = Self.relative(artifact.path, to: project.path) {
                        Text(where_)
                            .font(.caption2).foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.head)
                    }
                }
            }
            Spacer()
            Text(ByteFormat.string(artifact.bytes))
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            revealButton(artifact.path)
        }
        // Indented under the project heading. Without it the checkbox lines up
        // with the folder icon above and the two levels read as one flat list.
        .padding(.leading, 18)
        .help(artifact.kind.consequence)
    }

    private func cacheRow(_ cache: CategoryFinding) -> some View {
        let path = cache.paths.first ?? ""
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { checked.contains(path) },
                set: { on in
                    var next = checked
                    if on { next.insert(path) } else { next.remove(path) }
                    setChecked(next)
                }
            ))
            .labelsHidden()
            .disabled(path.isEmpty)

            VStack(alignment: .leading, spacing: 1) {
                Text(cache.category.title).lineLimit(1)
                Text(cache.category.risk.label)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(ByteFormat.string(cache.bytes))
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            revealButton(path)
        }
        .padding(.leading, 18)
        .help(cache.category.consequence)
    }

    private func revealButton(_ path: String) -> some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
        } label: {
            Image(systemName: "arrow.right.circle")
        }
        .buttonStyle(.borderless)
        .help("Reveal in Finder")
        .disabled(path.isEmpty)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ByteFormat.string(summary.bytes))
                    .font(.title3.weight(.semibold).monospacedDigit())
                Text("\(summary.count) item\(summary.count == 1 ? "" : "s") selected")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if summary.needingNetwork > 0 {
                // "Regenerable" quietly assumes you are online. Say it before the
                // user is on a plane wondering where node_modules went.
                Label("\(summary.needingNetwork) of these need a network to come back",
                      systemImage: "wifi")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
            Button("Add to Removal Queue") {
                var chosen = checked
                // Cache rows are staged through the same queue, but they are not
                // part of any project's artifact list.
                let cachePaths = Set(state.devCaches.compactMap(\.paths.first))
                let cacheItems = cachePaths.intersection(chosen).map { path -> RemovalItem in
                    let bytes = state.devCaches
                        .first { $0.paths.first == path }?.bytes ?? 0
                    return RemovalItem(path: path, onDisk: bytes)
                }
                chosen.subtract(cachePaths)
                state.enqueueDevArtifacts(chosen: chosen)
                if !cacheItems.isEmpty { state.enqueue(cacheItems) }
                setChecked([])
            }
            .buttonStyle(.borderedProminent)
            .disabled(checked.isEmpty)
        }
        .padding(12)
    }

    // MARK: - Formatting

    /// Colour carries the cost: amber for anything that needs a network, because
    /// that is the one that can strand you.
    private static func costBadge(_ cost: RegenerationCost) -> some View {
        let colour: Color = switch cost {
        case .rebuild: .green
        case .redownload: .orange
        case .sharedCache: .purple
        }
        return Text(cost.label)
            .font(.caption2)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(colour.opacity(0.18), in: .rect(cornerRadius: 3))
            .foregroundStyle(colour)
    }

    private func ageText(_ days: Int?) -> String {
        guard let days else { return "age unknown" }
        if days < 1 { return "edited today" }
        return "\(days)d since edited"
    }

    /// The folder holding the project, with the home directory collapsed.
    /// Truncated from the head by the caller, so the meaningful tail survives.
    private static func parentFolder(of path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        return parent.hasPrefix(home) ? "~" + parent.dropFirst(home.count) : parent
    }

    /// Where inside the project an artifact sits, or nil when it is at the top.
    private static func relative(_ path: String, to project: String) -> String? {
        let prefix = project.hasSuffix("/") ? project : project + "/"
        guard path.hasPrefix(prefix) else { return nil }
        let tail = (String(path.dropFirst(prefix.count)) as NSString).deletingLastPathComponent
        return tail.isEmpty ? nil : "in \(tail)"
    }
}
