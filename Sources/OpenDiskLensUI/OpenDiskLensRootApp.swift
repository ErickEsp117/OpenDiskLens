import SwiftUI
import AppKit
import OpenDiskLensCore

public struct OpenDiskLensRootApp: App {
    @State private var state = AppState()

    public init() {}

    public var body: some Scene {
        WindowGroup("OpenDiskLens") {
            // No .frame() here, deliberately.
            //
            // A .frame() on a WindowGroup's root pins the whole hierarchy to that
            // size and it never follows the window. Measured: with
            // `.frame(minWidth: 900, minHeight: 560)` the root laid out at exactly
            // 900×560 inside a 1710×985 window — and adding maxWidth/maxHeight of
            // .infinity did not change it. The 900×560 box was then centred, so the
            // sidebar's items, the breadcrumb, the table header and its first rows
            // all fell outside the visible area and the chart was clipped.
            //
            // Window sizing belongs to the scene: .defaultSize for the initial
            // size, minimums enforced by the window itself.
            MainWindow(state: state)
                // An explicit ideal size, with .infinity maxima.
                //
                // SwiftUI sizes a window from its content's IDEAL height, and a
                // `Table` reports roughly rowCount × rowHeight — measured, that made
                // the window 2 636 pt tall on a 1 072 pt screen, so two thirds of it
                // hung off the display and the app looked empty and broken.
                // Stating the ideal here overrides the Table's, while the .infinity
                // maxima keep every pane free to fill whatever the user resizes to.
                //
                // The earlier attempt used minWidth/minHeight only. That pinned the
                // hierarchy to 900×560 inside a larger window and centred it, which
                // is why the sidebar, breadcrumb and table header appeared to be
                // missing. The maxima are what prevent that.
                .frame(minWidth: 820, idealWidth: 1280, maxWidth: .infinity,
                       minHeight: 520, idealHeight: 800, maxHeight: .infinity)
        }
        .defaultSize(width: 1280, height: 820)
        // The window must be sized by its MINIMUM content size, not its ideal.
        //
        // A `Table` reports an ideal height of roughly rowCount × rowHeight, and
        // with the default resizability SwiftUI grows the *window* to fit that
        // ideal. Measured on a 985 pt-tall screen: the window became 1710×2636,
        // so most of it hung off the display and only a horizontal slice was
        // visible — which is why the sidebar's items, the breadcrumb, the picker
        // and the table's header all appeared to be missing, and the chart looked
        // clipped. Nothing was actually missing; the window was three times too
        // tall.
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Scan") {
                Button("Scan Home Folder") { state.startScan(path: NSHomeDirectory()) }
                    .keyboardShortcut("r")
                Button("Choose Folder…") { chooseFolder() }
                    .keyboardShortcut("o")
                if !state.availableVolumes.isEmpty {
                    Menu("Scan Volume") {
                        ForEach(state.availableVolumes) { volume in
                            Button(volume.displayName) { state.startScan(path: volume.mountPoint) }
                        }
                    }
                }
                Divider()
                Button("Stop") { state.cancelScan() }
                    .keyboardShortcut(".", modifiers: .command)
                Divider()
                Button("Go Up") { state.goUp() }
                    .keyboardShortcut(.upArrow, modifiers: .command)
            }
            CommandMenu("Remove") {
                // Cmd-Delete is the Finder gesture for "move this to the Trash",
                // so it does that here too — behind a confirmation that names the
                // size, and always reversible. Staging moves to Shift-Cmd-Delete,
                // since batching across folders is the rarer intent.
                Button("Move Selection to Trash…") { state.requestDirectTrash() }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(state.selection.isEmpty)
                Button("Add Selection to Removal Queue") { state.enqueueSelection() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(state.selection.isEmpty)
                Button("Show Removal Queue") { state.pane = .queue }
                    .keyboardShortcut("k")
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        if panel.runModal() == .OK, let url = panel.url {
            state.startScan(path: url.path(percentEncoded: false))
        }
    }
}

struct MainWindow: View {
    @Bindable var state: AppState

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, id: \.self, selection: Binding(
                get: { state.pane }, set: { state.pane = $0 ?? .explorer }
            )) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            // GeometryReader pins the content to the space actually available.
            //
            // Without it the hierarchy sizes itself from its children's IDEAL
            // heights — a `Table` asks for roughly rowCount × rowHeight — grows far
            // past the window, and is then anchored to its bottom. What that looked
            // like: a window showing the END of the file list, with the breadcrumb
            // and even the sidebar's own rows pushed off the top, which reads as
            // "the UI is empty and broken". Handing the children the real height
            // makes their scroll views scroll, instead of the layout growing.
            GeometryReader { geo in
                VStack(spacing: 0) {
                    if state.fdaStatus != .granted {
                        FDAGate(
                            status: state.fdaStatus,
                            deniedCount: state.result?.deniedPaths.count ?? 0,
                            onRecheck: { state.recheckPermissions() })
                        .padding(12)
                    }

                    switch state.phase {
                    case .idle:
                        EmptyStateView(state: state)
                    case .scanning(let progress):
                        ScanningView(progress: progress, onStop: { state.cancelScan() })
                    case .failed(let message):
                        ContentUnavailableView("Scan failed",
                                               systemImage: "exclamationmark.triangle",
                                               description: Text(message))
                    case .done:
                        content
                    }
                }
                // alignment: .top, because a VStack shorter than its frame is
                // centred by default — which floated the permissions banner into
                // the middle of the window on panes with a small empty state.
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            }
            .toolbar { toolbarContent }
            // Keeps the window inside the screen. See WindowClamp for why a
            // content-level .frame cannot do this precisely.
            .background(WindowClamp())

        }
    }

    @ViewBuilder
    private var content: some View {
        switch state.pane {
        case .explorer:
            ExplorerView(state: state)
        case .apps:
            AppsView(state: state)
        case .volumes:
            VolumesView(state: state)
        case .duplicates:
            DuplicatesView(state: state)
        case .developer:
            DeveloperView(state: state)
        case .queue:
            RemovalQueueView(state: state)
        case .biggestFiles:
            SmartListsView(state: state, mode: .biggestFiles)
        case .byKind:
            SmartListsView(state: state, mode: .byKind)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                state.startScan()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .help("Rescan (⌘R)")
        }
        ToolbarItem(placement: .status) {
            if let r = state.result {
                // Roomier than the default: the three figures were butting into
                // each other and into the pill's edges. A separator between the
                // headline number and its supporting detail also stops them
                // reading as one run-on string.
                HStack(spacing: 12) {
                    Text(ByteFormat.string(r.totalOnDisk))
                        .font(.title3.weight(.semibold))

                    Divider().frame(height: 14)

                    Text("\(r.totalFiles.formatted()) files")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Text(String(format: "%.1fs", r.elapsed))
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
            }
        }
    }
}

struct EmptyStateView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "internaldrive")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tint)
            Text("See where your storage actually went")
                .font(.title2.weight(.semibold))
            Text("OpenDiskLens reads sizes as they are on disk, counts hard-linked files once, "
                 + "and tells you what it could not read.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Scan Home Folder") { state.startScan(path: NSHomeDirectory()) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

            let otherVolumes = state.availableVolumes.filter { $0.mountPoint != "/" }
            if !otherVolumes.isEmpty {
                VStack(spacing: 8) {
                    Text("Or scan a connected volume")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    ForEach(otherVolumes) { volume in
                        Button {
                            state.startScan(path: volume.mountPoint)
                        } label: {
                            Label(
                                "\(volume.displayName) — \(ByteFormat.string(volume.freeBytes)) free",
                                systemImage: "externaldrive")
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ScanningView: View {
    let progress: ScanProgressSnapshot
    var onStop: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("\(progress.files) files · \(ByteFormat.string(progress.bytes))")
                .font(.title3.monospacedDigit())
            Text(progress.currentPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 520)
            Button("Stop", action: onStop)
                .keyboardShortcut(".", modifiers: .command)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
