import SwiftUI
import AppKit
import OpenDiskLensCore

/// Installed apps by total footprint, with the uninstall flow.
///
/// Answers the user's actual question — "which apps are eating my disk" — by
/// bundle size, and then makes removal reviewable: every candidate is listed with
/// its confidence, and only high-confidence ones start ticked.
struct AppsView: View {
    @Bindable var state: AppState
    @State private var selected: InstalledApp?

    var body: some View {
        HSplitView {
            // maxHeight: .infinity is what makes each pane FILL the split view.
            //
            // Without it both panes size to their ideal height and get centred
            // vertically, so the app list appeared as a short band floating in the
            // middle of an otherwise empty window — showing four apps out of ninety.
            appList
                .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            detail
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { await state.loadAppsIfNeeded() }
    }

    private var appList: some View {
        VStack(spacing: 0) {
            if state.isLoadingApps {
                ProgressView("Reading applications…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(state.apps, selection: Binding(
                    get: { selected?.id },
                    set: { id in selected = state.apps.first { $0.id == id } }
                )) { app in
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                            .resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name).lineLimit(1)
                            HStack(spacing: 5) {
                                if app.isSystem { tag("system", .secondary) }
                                if app.isRunning { tag("running", .orange) }
                                if app.isElectron { tag("electron", .purple) }
                                if app.isAppStore { tag("app store", .blue) }
                            }
                        }
                        Spacer()
                        Text(ByteFormat.string(app.bundleBytes))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .tag(app.id)
                }
            }
        }
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(color.opacity(0.18), in: .rect(cornerRadius: 3))
            .foregroundStyle(color)
    }

    @ViewBuilder
    private var detail: some View {
        if let app = selected {
            UninstallDetail(state: state, app: app)
        } else {
            ContentUnavailableView(
                "Select an application", systemImage: "app.dashed",
                description: Text("OpenDiskLens will show its size and everything it leaves behind."))
        }
    }
}

/// What removing one app would take with it.
struct UninstallDetail: View {
    @Bindable var state: AppState
    let app: InstalledApp

    @State private var plan: UninstallPlan?
    @State private var checked: Set<String> = []
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if loading {
                ProgressView("Looking for leftover files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let plan {
                if let refusal = plan.refusal {
                    refusalBanner(refusal)
                }
                itemList(plan)
                Divider()
                footer(plan)
            }
        }
        .task(id: app.id) { await load() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath))
                .resizable().frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.title3.weight(.semibold))
                Text(app.bundleIdentifier ?? "no bundle identifier")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Reveal") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: app.bundlePath)])
            }
        }
        .padding(12)
    }

    private func refusalBanner(_ refusal: UninstallRefusal) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(refusal.message).font(.callout)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12))
    }

    private func itemList(_ plan: UninstallPlan) -> some View {
        List {
            Section("Application") {
                row(path: Trasher.canonicalPath(app.bundlePath),
                    bytes: app.bundleBytes, kind: "Application bundle", confidence: nil)
            }
            if !plan.leftovers.isEmpty {
                Section("Leftover files (\(plan.leftovers.count))") {
                    ForEach(plan.leftovers) { leftover in
                        row(path: leftover.path, bytes: leftover.onDisk,
                            kind: leftover.kind, confidence: leftover.confidence,
                            needsAdmin: leftover.requiresAdmin)
                    }
                }
            }
        }
    }

    private func row(path: String, bytes: Int64, kind: String,
                     confidence: MatchConfidence?, needsAdmin: Bool = false) -> some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(
                get: { checked.contains(path) },
                set: { on in if on { checked.insert(path) } else { checked.remove(path) } }
            ))
            .labelsHidden()

            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(kind).font(.caption).foregroundStyle(.secondary)
                    if let confidence {
                        Text(confidence.label)
                            .font(.caption2)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(confidenceColor(confidence).opacity(0.18),
                                        in: .rect(cornerRadius: 3))
                            .foregroundStyle(confidenceColor(confidence))
                    }
                    if needsAdmin {
                        Text("needs admin").font(.caption2).foregroundStyle(.orange)
                    }
                }
            }
            Spacer()
            Text(ByteFormat.string(bytes)).font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .help(path)
    }

    /// Amber for a name-only guess: the colour itself should say "look at this".
    private func confidenceColor(_ c: MatchConfidence) -> Color {
        switch c {
        case .exact: .green
        case .vendor: .blue
        case .name: .orange
        }
    }

    private func footer(_ plan: UninstallPlan) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(ByteFormat.string(plan.reclaimableBytes(selection: checked)))
                    .font(.title3.weight(.semibold).monospacedDigit())
                Text("\(checked.count) item\(checked.count == 1 ? "" : "s") selected")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Add to Removal Queue") {
                state.enqueue(plan.removalItems(selection: checked))
            }
            .buttonStyle(.borderedProminent)
            .disabled(!plan.canProceed || checked.isEmpty)
        }
        .padding(12)
    }

    private func load() async {
        loading = true
        let built = await state.buildPlan(for: app)
        plan = built
        // Start from the engine's own pre-selection: bundle + exact/vendor only.
        checked = built.selected
        loading = false
    }
}
