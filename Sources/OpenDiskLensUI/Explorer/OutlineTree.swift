import SwiftUI
import AppKit
import OpenDiskLensCore

/// The whole scanned tree as an expandable outline.
///
/// `NSOutlineView` rather than SwiftUI's `OutlineGroup`: this tree has 1.6M nodes,
/// and `OutlineGroup` builds a view for every row it knows about, expanded or not.
/// `NSOutlineView` asks for children lazily and reuses row views, so an unexpanded
/// million-node tree costs exactly as much as a ten-node one.
///
/// Rows are addressed by the arena's `Int32` index. They are boxed in a class only
/// because the API is `Any`-based and needs reference identity for expansion state
/// to survive reloads.
struct OutlineTree: NSViewRepresentable {
    let result: ScanResult
    @Binding var selection: Set<Int32>
    var onOpen: (Int32) -> Void

    final class Node {
        let index: Int32
        init(_ index: Int32) { self.index = index }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = NSOutlineView()
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.rowSizeStyle = .default
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.indentationPerLevel = 14
        outline.style = .inset
        outline.autoresizesOutlineColumn = false
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.doubleClicked(_:))

        let name = NSTableColumn(identifier: .init("name"))
        name.title = "Name"
        name.width = 340
        name.minWidth = 160
        outline.addTableColumn(name)
        outline.outlineTableColumn = name

        let size = NSTableColumn(identifier: .init("size"))
        size.title = "Size"
        size.width = 96
        size.minWidth = 70
        outline.addTableColumn(size)

        let share = NSTableColumn(identifier: .init("share"))
        share.title = "Share"
        share.width = 70
        outline.addTableColumn(share)

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let outline = scroll.documentView as? NSOutlineView else { return }
        context.coordinator.parent = self

        // Only reload when the underlying tree actually changed. Reloading on every
        // SwiftUI update would collapse the user's expanded rows on each keystroke.
        let fingerprint = "\(result.rootPath)-\(result.arena.count)"
        if context.coordinator.fingerprint != fingerprint {
            context.coordinator.fingerprint = fingerprint
            context.coordinator.cache.removeAll()
            outline.reloadData()
            if result.arena.count > 1 { outline.expandItem(context.coordinator.node(for: 0)) }
        }
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        var parent: OutlineTree
        var fingerprint = ""
        /// One `Node` per index, so `NSOutlineView` sees stable identities and can
        /// keep track of what is expanded.
        var cache: [Int32: Node] = [:]

        init(_ parent: OutlineTree) { self.parent = parent }

        func node(for index: Int32) -> Node {
            if let existing = cache[index] { return existing }
            let created = Node(index)
            cache[index] = created
            return created
        }

        private var arena: NodeArena { parent.result.arena }

        /// Children sorted largest first, computed on demand.
        ///
        /// Sorting only the directory being expanded is what keeps this lazy: the
        /// alternative, sorting the whole tree up front, is the cost we are avoiding.
        private func children(of index: Int32) -> [Int32] {
            arena.children(index).sorted { arena.onDisk($0) > arena.onDisk($1) }
        }

        // MARK: - Data source

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard parent.result.arena.count > 0 else { return 0 }
            guard let node = item as? Node else { return 1 }   // the scan root
            return arena.isDirectory(node.index) ? children(of: node.index).count : 0
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? Node else { return self.node(for: 0) }
            let kids = children(of: node.index)
            return self.node(for: kids[index])
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let node = item as? Node else { return false }
            return arena.isDirectory(node.index) && !arena.children(node.index).isEmpty
        }

        // MARK: - Delegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?,
                         item: Any) -> NSView? {
            guard let node = item as? Node, let column = tableColumn else { return nil }
            let identifier = column.identifier
            let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
                ?? Self.makeCell(identifier: identifier)

            let index = node.index
            switch identifier.rawValue {
            case "name":
                let isDirectory = arena.isDirectory(index)
                cell.textField?.stringValue = index == 0
                    ? (parent.result.rootPath as NSString).lastPathComponent
                    : arena.name(index)
                cell.imageView?.image = NSImage(
                    systemSymbolName: isDirectory ? "folder.fill" : "doc",
                    accessibilityDescription: nil)
                cell.imageView?.contentTintColor = isDirectory ? .controlAccentColor : .secondaryLabelColor
            case "size":
                cell.textField?.stringValue = ByteFormat.string(arena.onDisk(index))
                cell.textField?.alignment = .right
            case "share":
                let parentIndex = index == 0 ? 0 : arena.parentIndex(index)
                let total = max(arena.onDisk(parentIndex), 1)
                let share = Double(arena.onDisk(index)) / Double(total) * 100
                cell.textField?.stringValue = index == 0 ? "—" : String(format: "%.1f%%", share)
                cell.textField?.alignment = .right
                cell.textField?.textColor = .secondaryLabelColor
            default:
                break
            }
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard let outline = notification.object as? NSOutlineView else { return }
            var selected = Set<Int32>()
            for row in outline.selectedRowIndexes {
                if let node = outline.item(atRow: row) as? Node { selected.insert(node.index) }
            }
            // Bindings must not be written during view update.
            let binding = parent.$selection
            DispatchQueue.main.async { binding.wrappedValue = selected }
        }

        @objc func doubleClicked(_ sender: NSOutlineView) {
            guard let node = sender.item(atRow: sender.clickedRow) as? Node else { return }
            parent.onOpen(node.index)
        }

        /// A cell with an icon and a label, built once and then reused by identifier.
        private static func makeCell(identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = identifier

            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text

            if identifier.rawValue == "name" {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 16),
                    text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                    text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            } else {
                NSLayoutConstraint.activate([
                    text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                    text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                    text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
            }
            return cell
        }
    }
}
