import SwiftUI
import AppKit

private final class LibraryCell: NSCollectionViewItem {
    private let preview = NSHostingView(rootView: AnyView(EmptyView()))
    override func loadView() { view = preview }
    override var isSelected: Bool { didSet { style() } }
    private func style() {
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        view.layer?.borderWidth = isSelected ? 3 : 0
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
    }
    func show(_ shot: Shot, url: URL, cropped: Bool) {
        preview.rootView = AnyView(GeometryReader { geo in
            Thumbnail(url: url, transparent: true, fill: cropped)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .clipped().overlay(alignment: .bottomTrailing) {
                    if cropped { Text("Long image").font(.caption2).padding(3).background(.regularMaterial, in: Capsule()).padding(4) }
                }
        }.id(shot.id))
        style()
        view.toolTip = shot.originalName
        view.setAccessibilityLabel(shot.originalName)
    }
}

private final class ImageCollection: NSCollectionView {
    var actions: ((Set<IndexPath>) -> NSMenu)?
    var trashSelection: (() -> Void)?
    var selectionChanged: ((Set<IndexPath>) -> Void)?
    var anchor: IndexPath?
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = indexPathForItem(at: point) else {
            anchor = nil
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        let modifiers = event.modifierFlags
        if modifiers.contains(.shift), let anchor {
            let ordered = (0..<numberOfSections).flatMap { section in
                (0..<numberOfItems(inSection: section)).map { IndexPath(item: $0, section: section) }
            }
            if let start = ordered.firstIndex(of: anchor), let end = ordered.firstIndex(of: hit) {
                let range = Set(ordered[min(start,end)...max(start,end)])
                selectionIndexPaths = modifiers.contains(.command) ? selectionIndexPaths.union(range) : range
                selectionChanged?(selectionIndexPaths)
                return
            }
        }
        if !modifiers.contains(.command), selectionIndexPaths.count > 1, selectionIndexPaths.contains(hit) {
            // A click excludes this photo, while a drag exports the current group.
            let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]
            while let next = window?.nextEvent(matching: mask, until: .distantFuture,
                                               inMode: .eventTracking, dequeue: false) {
                if next.type == .leftMouseUp { break }
                let delta = next.locationInWindow
                if hypot(delta.x - event.locationInWindow.x, delta.y - event.locationInWindow.y) >= 4 {
                    // Leave the threshold-crossing event for AppKit's drag tracking.
                    super.mouseDown(with: event)
                    return
                }
                _ = window?.nextEvent(matching: mask, until: .distantPast, inMode: .eventTracking, dequeue: true)
            }
            selectionIndexPaths.remove(hit)
            selectionChanged?(selectionIndexPaths)
            return
        }
        anchor = hit
        super.mouseDown(with: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let hit = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !selectionIndexPaths.contains(hit) { selectionIndexPaths = [hit]; anchor = hit }
        return actions?(selectionIndexPaths)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 && event.modifierFlags.contains(.command) { trashSelection?(); return }
        super.keyDown(with: event)
    }
}

struct LibraryGrid: NSViewRepresentable {
    let sections: [(title: String, shots: [Shot])]
    let store: ShotStore
    let selection: Set<UUID>
    let select: (Set<UUID>) -> Void
    let menu: (Set<UUID>) -> NSMenu
    let trash: (Set<UUID>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let grid = ImageCollection()
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 4, left: 4, bottom: 12, right: 4)
        layout.headerReferenceSize = CGSize(width: 1, height: 28)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.backgroundColors = [.clear]
        grid.register(LibraryCell.self, forItemWithIdentifier: .init("shot"))
        grid.register(GridHeading.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: .init("day"))
        grid.delegate = context.coordinator
        grid.dataSource = context.coordinator
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = grid
        grid.frame.size.width = scroll.contentSize.width
        grid.autoresizingMask = [.width]
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let grid = scroll.documentView as? ImageCollection else { return }
        let c = context.coordinator
        let ids = sections.map { $0.shots.map(\.id) }
        c.parent = self
        if ids != c.ids { grid.anchor = nil; c.ids = ids; grid.reloadData() }
        var paths = Set<IndexPath>()
        for (s, rows) in ids.enumerated() {
            for (i, id) in rows.enumerated() where selection.contains(id) { paths.insert(IndexPath(item: i, section: s)) }
        }
        if paths != grid.selectionIndexPaths { grid.selectionIndexPaths = paths }
        grid.selectionChanged = { c.parent.select(c.selected($0)) }
        grid.actions = { paths in let ids = c.selected(paths); c.parent.select(ids); return c.parent.menu(ids) }
        grid.trashSelection = { [weak grid] in c.parent.trash(c.selected(grid?.selectionIndexPaths ?? [])) }
    }
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        var parent: LibraryGrid
        var ids: [[UUID]] = []
        init(_ parent: LibraryGrid) { self.parent = parent }
        func selected(_ paths: Set<IndexPath>) -> Set<UUID> {
            Set(paths.compactMap { p in ids.indices.contains(p.section) && ids[p.section].indices.contains(p.item) ? ids[p.section][p.item] : nil })
        }
        private var dragURLs: [UUID: URL] = [:]
        func collectionView(_ grid: NSCollectionView, canDragItemsAt paths: Set<IndexPath>, with event: NSEvent) -> Bool {
            let shots = paths.sorted().map { parent.sections[$0.section].shots[$0.item] }
            dragURLs = parent.store.shareFiles(shots) ?? [:]
            return !dragURLs.isEmpty
        }
        func collectionView(_ grid: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
            dragURLs[parent.sections[path.section].shots[path.item].id] as NSURL?
        }
        func numberOfSections(in collectionView: NSCollectionView) -> Int { parent.sections.count }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { parent.sections[section].shots.count }
        func collectionView(_ grid: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
            let cell = grid.makeItem(withIdentifier: .init("shot"), for: path) as! LibraryCell
            let shot = parent.sections[path.section].shots[path.item]
            let url = parent.store.imageURL(shot)
            let size = TrayLayout.imageSize(url)
            cell.show(shot, url: url, cropped: size.height > size.width * 2.3)
            return cell
        }
        func collectionView(_ grid: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt path: IndexPath) -> NSSize {
            let size = TrayLayout.imageSize(parent.store.imageURL(parent.sections[path.section].shots[path.item]))
            let ratio = max(0.01, size.width / max(1, size.height))
            let width = min(max(60, grid.bounds.width - 18), max(65, 108 * ratio))
            return CGSize(width: width, height: min(140, width / ratio))
        }
        func collectionView(_ grid: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at path: IndexPath) -> NSView {
            let heading = grid.makeSupplementaryView(ofKind: kind, withIdentifier: .init("day"), for: path) as! GridHeading
            heading.label.stringValue = parent.sections[path.section].title
            return heading
        }
        func collectionView(_ grid: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { parent.select(selected(grid.selectionIndexPaths)) }
        func collectionView(_ grid: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { parent.select(selected(grid.selectionIndexPaths)) }
    }
}
private final class GridHeading: NSView {
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); label.frame = bounds.insetBy(dx: 4, dy: 4) }
}
final class LibraryMenuItem: NSMenuItem {
    let performAction: () -> Void
    init(_ title: String, perform: @escaping () -> Void) {
        performAction = perform
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { performAction() }
}
