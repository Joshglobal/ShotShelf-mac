import SwiftUI
import UniformTypeIdentifiers

struct ImageFileDrop: ViewModifier {
    let store: ShotStore
    var folder: UUID? = nil
    @State private var targeted = false
    func body(content: Content) -> some View {
        content
            .overlay { if targeted { RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 3).allowsHitTesting(false) } }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $targeted) { providers in
                for provider in providers {
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                        let url: URL?
                        if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                        else { url = item as? URL }
                        Task { @MainActor in
                            guard let url, url.isFileURL else { store.error = error?.localizedDescription ?? "Drop image files from Finder."; return }
                            let access = url.startAccessingSecurityScopedResource()
                            defer { if access { url.stopAccessingSecurityScopedResource() } }
                            if let id = store.ingest(url), let folder { store.addToCollection(folder, ids: [id]) }
                        }
                    }
                }
                return !providers.isEmpty
            }
    }
}

struct Thumbnail: View {
    let url: URL
    var transparent = false
    var fill = false
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if !transparent { Color(nsColor: .controlBackgroundColor) }
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit) }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }.task(id: url) {
            let cg = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1000, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil as CGImage? }
                return cg
            }.value
            image = cg.map { NSImage(cgImage: $0, size: .zero) }
        }
    }
}
struct LibraryView: View {
    @ObservedObject var store: ShotStore
    let app: AppDelegate
    @AppStorage("libraryShowsDetails") private var showsDetails = true
    @State private var collageIDs: Set<UUID> = []
    @State private var newCollection = ""
    @State private var creatingCollection = false
    @State private var pendingTrash = Set<UUID>()
    @State private var renameID: UUID?
    @State private var name = ""
    @State private var bulkTag = ""
    @State private var dialogIDs: Set<UUID> = []
    @State private var tagging = false
    private var daySections: [(title: String, shots: [Shot])] {
        let calendar = Calendar.current
        var result: [(title: String, shots: [Shot])] = []
        for shot in store.filtered {
            let title: String
            if calendar.isDateInToday(shot.created) { title = "Today" }
            else if calendar.isDateInYesterday(shot.created) { title = "Yesterday" }
            else if calendar.isDate(shot.created, equalTo: Date(), toGranularity: .year) { title = shot.created.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) }
            else { title = shot.created.formatted(.dateTime.month(.abbreviated).day().year()) }
            if result.last?.title == title { result[result.count - 1].shots.append(shot) } else { result.append((title, [shot])) }
        }
        return result
    }
    private func choose(_ folder: UUID?, pinned: Bool = false) {
        store.selectedCollection = folder
        store.pinnedOnly = pinned
        store.selected = store.filtered.first?.id
        collageIDs = Set(store.selected.map { [$0] } ?? [])
    }
    private func actions(_ ids: Set<UUID>) -> NSMenu {
        let shots = store.filtered.filter { ids.contains($0.id) }
        let menu = NSMenu()
        if let shot = shots.first, shots.count == 1 {
            menu.addItem(LibraryMenuItem("Copy image") { store.copyImage(shot) })
            menu.addItem(LibraryMenuItem("Rename…") { name = shot.originalName; renameID = shot.id })
            menu.addItem(LibraryMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.imageURL(shot)]) })
            menu.addItem(LibraryMenuItem("Open in Preview") { NSWorkspace.shared.open(store.imageURL(shot)) })
            menu.addItem(LibraryMenuItem("Export original…") { app.exportImage(shot) })
        } else {
            menu.addItem(LibraryMenuItem("Copy files") {
                guard let urls = store.shareFiles(shots) else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(shots.compactMap { urls[$0.id] as NSURL? })
            })
        }
        let folders = NSMenu()
        for folder in store.collections {
            folders.addItem(LibraryMenuItem(folder.name) { store.addToCollection(folder.id, ids: ids) })
        }
        folders.addItem(LibraryMenuItem("New folder…") { dialogIDs = ids; creatingCollection = true })
        let item = NSMenuItem(title: "Add to folder", action: nil, keyEquivalent: "")
        item.submenu = folders
        menu.addItem(item)
        if let folder = store.selectedCollection {
            menu.addItem(LibraryMenuItem("Remove from this folder") { store.removeFromCollection(folder, ids: ids) })
        }
        menu.addItem(LibraryMenuItem("Edit tags…") { dialogIDs = ids; tagging = true })
        menu.addItem(LibraryMenuItem("Create collage…") { app.exportCollage(shots) })
        menu.addItem(.separator())
        menu.addItem(LibraryMenuItem("Remove from tray") { ids.forEach { app.tray.dismiss($0) } })
        menu.addItem(LibraryMenuItem("Move library copies to Trash…") { pendingTrash = ids })
        return menu
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 25, height: 25)
                    .accessibilityHidden(true)
                Spacer()
                Button { app.captureFullScreen() } label: { Label("Entire screen", systemImage: "display") }
                Button { app.chooseArea() } label: { Label("Choose area", systemImage: "viewfinder") }
                Button { app.repeatArea() } label: { Label("Repeat area", systemImage: "repeat") }
                Divider().frame(height: 16)
                Button { app.showRecordings() } label: { Label("Record video", systemImage: "video") }
                TrayVisibilityButton(app: app, tray: app.tray)
            }.padding(12)
            Divider()
            HSplitView {
                VStack(alignment: .leading, spacing: 12) {
                    Button("All screenshots") { choose(nil) }.fontWeight(store.selectedCollection == nil && !store.pinnedOnly ? .semibold : .regular)
                    Button("Pinned") { choose(nil, pinned: true) }.fontWeight(store.pinnedOnly ? .semibold : .regular)
                    Divider()
                    HStack { Text("Folders").foregroundStyle(.secondary); Spacer()
                        Button { dialogIDs = []; creatingCollection = true } label: { Image(systemName: "plus") }.help("New folder")
                    }
                    ScrollView { VStack(alignment: .leading, spacing: 9) {
                        ForEach(store.collections) { folder in
                            Button { choose(folder.id) } label: { Label(folder.name, systemImage: "folder").lineLimit(1) }
                                .fontWeight(store.selectedCollection == folder.id ? .semibold : .regular)
                                .modifier(ImageFileDrop(store: store, folder: folder.id))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading) }
                    Divider()
                    Link("GitHub ↗", destination: URL(string: "https://github.com/Joshglobal/ShotShelf-mac")!).font(.caption)
                    Button { app.showSettings() } label: { Label("Settings", systemImage: "gearshape") }
                }.buttonStyle(.plain).padding(12).frame(minWidth: 112, idealWidth: 140, maxWidth: 190)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(store.collections.first { $0.id == store.selectedCollection }?.name ?? (store.pinnedOnly ? "Pinned" : "All screenshots")).font(.headline)
                        Spacer()
                        Button { app.importImages() } label: { Image(systemName: "plus") }.help("Add images from Finder…").accessibilityLabel("Add images from Finder")
                        Button { showsDetails.toggle() } label: {
                            Label(showsDetails ? "Hide details" : "Show details", systemImage: "sidebar.right")
                        }
                        .labelStyle(.iconOnly)
                        .help(showsDetails ? "Hide details for gallery mode" : "Show screenshot details")
                    }
                    TextField("Search screenshots", text: $store.query).textFieldStyle(.roundedBorder)
                    LibraryGrid(sections: daySections, store: store, selection: collageIDs, select: { ids in
                        collageIDs = ids
                        if ids.count == 1 { store.selected = ids.first }
                    }, menu: actions, trash: { pendingTrash = $0 })
                    .overlay { if store.filtered.isEmpty { Text("No matching images").foregroundStyle(.secondary) } }
                    Text(collageIDs.count > 1 ? "\(collageIDs.count) selected" : store.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.padding(12).frame(minWidth: 250, idealWidth: 420)
                .modifier(ImageFileDrop(store: store, folder: store.selectedCollection))
                if showsDetails {
                    if let shot = store.current, store.filtered.contains(where: { $0.id == shot.id }) {
                        DetailView(store: store, shotID: shot.id, app: app).id(shot.id).frame(minWidth: 420)
                    } else { Text("Select a screenshot").foregroundStyle(.secondary).frame(minWidth: 420, maxWidth: .infinity) }
                }
            }
        }.frame(minWidth: 900, minHeight: 600)
        .onAppear { if let id = store.selected { collageIDs = [id] } }
        .onChange(of: store.selected) { id in if let id, !collageIDs.contains(id) { collageIDs = [id] } }
        .onChange(of: store.filtered.map(\.id)) { ids in collageIDs.formIntersection(Set(ids)) }
        .alert("New folder", isPresented: $creatingCollection) {
            TextField("Folder name", text: $newCollection)
            Button("Create") { if let folder = store.createCollection(newCollection) { store.addToCollection(folder, ids: dialogIDs); choose(folder) }; newCollection = "" }
            Button("Cancel", role: .cancel) { newCollection = "" }
        }
        .alert("Rename screenshot", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") { if let id = renameID { _ = store.rename(id, to: name) }; renameID = nil }
            Button("Cancel", role: .cancel) { renameID = nil }
        }
        .alert("Edit tags", isPresented: $tagging) {
            TextField("Comma-separated tags", text: $bulkTag)
            Button("Add") { store.bulkTags(bulkTag, ids: dialogIDs); bulkTag = "" }
            Button("Remove") { store.bulkTags(bulkTag, ids: dialogIDs, remove: true); bulkTag = "" }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Move \(pendingTrash.count) library copies to Trash?", isPresented: Binding(get: { !pendingTrash.isEmpty }, set: { if !$0 { pendingTrash = [] } })) {
            Button("Move to Trash", role: .destructive) { store.trashGroup(store.shots.filter { pendingTrash.contains($0.id) }); pendingTrash = [] }
            Button("Cancel", role: .cancel) { pendingTrash = [] }
        } message: { Text("Original files stay in their folders. Use Undo Move to Trash from ShotShelf’s menu bar icon to restore library copies.") }
        .alert("ShotShelf", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) { Button("OK") { store.error = nil } } message: { Text(store.error ?? "") }
    }
}
private struct TrayVisibilityButton: View {
    let app: AppDelegate
    @ObservedObject var tray: TrayState
    var body: some View {
        Button(app.shelf?.isVisible == true && !tray.collapsed ? "Hide tray" : "Show tray") { app.toggleShelf() }
    }
}

struct DetailView: View {
    @ObservedObject var store: ShotStore
    let shotID: UUID
    let app: AppDelegate
    @State private var newFolder = false
    @State private var newFolderName = ""
    @State private var tab = "Text"
    @State private var question = ""
    @AppStorage("floatingEnabled") private var floating = true
    var shot: Shot? { store.shots.first { $0.id == shotID } }
    func field(_ key: WritableKeyPath<Shot, String>) -> Binding<String> {
        Binding(get: { shot?[keyPath: key] ?? "" }, set: { value in store.editText(shotID, key, value: value) })
    }
    var body: some View {
        if let shot {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(shot.created.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())).font(.headline).lineLimit(1)
                        Text(shot.originalName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    Spacer()
                    Button { store.update(shot.id) { $0.pinned.toggle() } } label: { Image(systemName: shot.pinned ? "pin.fill" : "pin") }.help("Pin screenshot")

                }
                Thumbnail(url: store.imageURL(shot), transparent: true).padding(10)
                    .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 420)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .layoutPriority(1)
                    .onDrag { store.dragProvider(shot) }
                    .help("Drag to share")
                HStack(spacing: 8) {
                    Button { app.imageWindows.annotate(shot, store: app.store) } label: { Label("Annotate", systemImage: "pencil.tip.crop.circle") }
                    Button { store.copyImage(shot) } label: { Label("Copy image", systemImage: "doc.on.doc") }
                    Button { store.copyText(shot) } label: { Label("Copy text", systemImage: "text.viewfinder") }.disabled(shot.text.isEmpty)
                    Spacer()
                    if floating {
                        Button { app.imageWindows.float(shot, store: app.store) } label: { Image(systemName: "pip") }.help("Float on screen")
                    }
                }
                Picker("Details", selection: $tab) { Text("Text").tag("Text"); Text("Organize").tag("Organize") }.pickerStyle(.segmented).labelsHidden()
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        if tab == "Text" {
                            HStack { Text(shot.ocrComplete ? "Recognized on this Mac" : "Recognizing text…").font(.headline); Spacer(); Button("Retry") { store.recognize(shot.id) } }
                            Text(shot.text.isEmpty ? "No text found yet." : shot.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Menu("Add to folder…") {
                                ForEach(store.collections) { folder in
                                    Button(folder.name) { store.addToCollection(folder.id, ids: [shot.id]) }
                                }
                                Button("New folder…") { newFolderName = ""; newFolder = true }
                            }
                            ForEach(store.collections.filter { $0.shotIDs.contains(shot.id) }) { folder in
                                Label(folder.name, systemImage: "folder")
                            }
                            Text("Tags").font(.subheadline.weight(.semibold))
                            TextField("Comma-separated, e.g. design, travel", text: field(\.tags)).textFieldStyle(.roundedBorder)
                            Text("Notes").font(.subheadline.weight(.semibold))
                            TextEditor(text: field(\.notes)).font(.body).frame(minHeight: 110).padding(5).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                            DisclosureGroup("Ask AI") {
                            Label("Only this screenshot is sent when you ask.", systemImage: "hand.raised").font(.callout)
                            Text("Uses your signed-in Claude Code. Your notes and this screenshot’s recent conversation are included. Answers are saved locally.").font(.caption).foregroundStyle(.secondary)
                            Button("Suggest tags and a note") { store.ask(shot, question: "Return exactly two plain text lines. First line: Tags: followed by 3–5 comma-separated short tags. Second line: Note: followed by a one-sentence description.", describe: true) }.disabled(store.aiBusy != nil)
                            if !shot.summary.isEmpty {
                                Text(shot.summary).textSelection(.enabled)
                                ForEach(shot.summary.components(separatedBy: .newlines), id: \.self) { line in
                                    if line.hasPrefix("Tags:") {
                                        Button("Add suggested tags") { store.bulkTags(String(line.dropFirst(5)), ids: [shot.id]) }
                                    } else if line.hasPrefix("Note:") {
                                        Button("Append suggested note") {
                                            store.editText(shot.id, \.notes, value: [shot.notes, String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }.joined(separator: "\n"))
                                        }
                                    }
                                }
                            }
                            ForEach(shot.conversation) { turn in
                                Divider()
                                Text(turn.question).font(.headline)
                                Text(turn.answer).textSelection(.enabled)
                            }
                            HStack(alignment: .top) {
                                TextField("Ask about this screenshot…", text: $question, axis: .vertical).textFieldStyle(.roundedBorder).onSubmit { send(shot) }
                                Button("Ask") { send(shot) }.disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.aiBusy != nil)
                            }
                            if store.aiBusy == shot.id { HStack { ProgressView().controlSize(.small); Text("Asking Claude…").foregroundStyle(.secondary) } }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
                }
            }.padding(20)
                .alert("New folder", isPresented: $newFolder) {
                    TextField("Name", text: $newFolderName)
                    Button("Create") { if let id = store.createCollection(newFolderName) { store.addToCollection(id, ids: [shot.id]) } }
                    Button("Cancel", role: .cancel) {}
                }

        }
    }
    func send(_ shot: Shot) {
        let value = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, store.aiBusy == nil else { return }
        store.ask(shot, question: value); question = ""
    }
}

@MainActor final class TrayState: ObservableObject {
    @Published var collapsed = false
    @Published var dismissed: Set<UUID> = []
    private let preferences: UserDefaults?
    init(preferences: UserDefaults? = .standard) {
        self.preferences = preferences
        dismissed = Set((preferences?.stringArray(forKey: "archivedTrayIDs") ?? []).compactMap(UUID.init(uuidString:)))
    }
    func visible(_ shots: [Shot]) -> [Shot] { Array(shots.prefix(20)).filter { !dismissed.contains($0.id) } }
    @Published private(set) var reviewIDs: [UUID]?
    @Published var filmID: UUID?
    @Published private(set) var filmPage = 0
    func lastPage(_ count: Int) -> Int { max(0, (count - 2) / 3) }
    func page(_ count: Int) -> Int { min(filmPage, lastPage(count)) }
    func filmThumbnails(_ shots: [Shot]) -> [Shot] {
        Array(shots.dropFirst(1 + page(shots.count) * 3).prefix(3))
    }
    func turnPage(_ direction: Int, shots: [Shot]) {
        let next = min(lastPage(shots.count), max(0, page(shots.count) + direction))
        guard next != page(shots.count) else { return }
        hold(shots)
        filmPage = next
    }
    func hold(_ shots: [Shot]) {
        if reviewIDs == nil { reviewIDs = shots.map(\.id) }
    }
    func displayed(_ shots: [Shot]) -> [Shot] {
        guard let reviewIDs else { return visible(shots) }
        let wanted = Set(reviewIDs).subtracting(dismissed)
        return shots.filter { wanted.contains($0.id) }
    }
    func latest() { reviewIDs = nil; filmID = nil; filmPage = 0 }
    func dismiss(_ id: UUID) {
        dismissed.insert(id)
        preferences?.set(dismissed.map(\.uuidString), forKey: "archivedTrayIDs")
    }
}
enum TrayLayout {
    private static let cache = NSCache<NSURL, NSValue>()
    static func imageSize(_ url: URL) -> CGSize {
        if let cached = cache.object(forKey: url as NSURL) { return cached.sizeValue }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0 else { return CGSize(width: 242, height: 128) }
        let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let density = max(1, dpi / 72)
        let swapped = (5...8).contains((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        let w = CGFloat(swapped ? height.doubleValue : width.doubleValue) / density
        let h = CGFloat(swapped ? width.doubleValue : height.doubleValue) / density
        let scale = min(1, 242 / w, 168 / h)
        let size = CGSize(width: w * scale, height: h * scale)
        cache.setObject(NSValue(size: size), forKey: url as NSURL)
        return size
    }

}
struct ShelfView: View {
    @ObservedObject var store: ShotStore
    @ObservedObject var tray: TrayState
    let app: AppDelegate
    @AppStorage("trayArrangement") private var arrangement = TrayArrangement.packed
    @AppStorage("trayHandleStyle") private var handleStyle = TrayHandleStyle.line
    @State private var pointerInside = false
    var shots: [Shot] { tray.displayed(store.shots) }
    @State private var browsingPacked = false
    var page: Int { tray.page(shots.count) }
    func turnPage(_ direction: Int) { tray.turnPage(direction, shots: shots) }
    var advanceFilm: (() -> Void)? { arrangement == .filmstrip ? { turnPage(1) } : nil }
    var downwardAction: (() -> Void)? {
        if arrangement == .packed && browsingPacked { return nil }
        if arrangement == .filmstrip && page > 0 { return { turnPage(-1) } }
        return { app.hideShelf() }
    }
    @ViewBuilder var packed: some View {
        let captures = shots
        let rows = PackedTrayRow.make(captures.map { TrayLayout.imageSize(store.imageURL($0)) })
        ScrollView {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(rows[row].columns.indices, id: \.self) { col in
                            VStack(alignment: .trailing, spacing: 6) {
                                ForEach(rows[row].columns[col], id: \.self) { index in
                                    let shot = captures[index]
                                    TrayThumbnail(store: store, shot: shot, tray: tray, app: app, downwardAction: downwardAction).id(shot.id)
                                }
                            }
                        }
                    }
                }
            }.frame(width: 242, alignment: .trailing).padding(6)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: TrayScrollOffset.self, value: geo.frame(in: .named("packedTray")).minY)
                })
        }.coordinateSpace(name: "packedTray").scrollIndicators(.hidden)
            .onPreferenceChange(TrayScrollOffset.self) { offset in
                browsingPacked = offset < -2
                if browsingPacked { tray.hold(captures) }
                else if !pointerInside && tray.reviewIDs != nil { tray.latest() }
            }
    }
    @ViewBuilder var filmstrip: some View {
        let captures = shots
        if let selected = captures.first(where: { $0.id == tray.filmID }) ?? captures.first {
            VStack(alignment: .trailing, spacing: 5) {
                TrayThumbnail(store: store, shot: selected, tray: tray, app: app, downwardAction: downwardAction, advance: advanceFilm)
                    .id(selected.id).frame(maxHeight: .infinity, alignment: .bottomTrailing)
                if captures.count > 1 {
                    HStack(spacing: 5) {
                        Button { turnPage(-1) } label: { Image(systemName: "chevron.left") }
                            .disabled(page == 0).accessibilityLabel("Newer thumbnails")
                        ForEach(tray.filmThumbnails(captures)) { shot in
                            Button {
                                tray.hold(captures)
                                tray.filmID = shot.id
                            } label: {
                                Thumbnail(url: store.imageURL(shot), transparent: true)
                                    .frame(width: 58, height: 40)
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(shot.id == selected.id ? Color.accentColor : .clear, lineWidth: 2))
                            }.accessibilityLabel("Preview " + shot.originalName)
                        }
                        Button { turnPage(1) } label: { Image(systemName: "chevron.right") }
                            .disabled(page >= tray.lastPage(captures.count)).accessibilityLabel("Older thumbnails")
                    }.buttonStyle(.plain).padding(3).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
                if tray.reviewIDs != nil { Button("Back to latest") { tray.latest() }.controlSize(.small) }
            }
        }
    }
    var body: some View {
        Group {
            if tray.collapsed {
                Button { tray.collapsed = false; app.presentTray() } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "square.on.square")
                        Text("\(shots.count)").monospacedDigit()
                    }.font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.regularMaterial, in: Capsule())
                }.buttonStyle(.plain).help("Hover or click to show screenshots")
                    .onHover { app.hoverCollapsedTray($0) }
                    .accessibilityLabel("Show \(shots.count) screenshots")
            } else {
                VStack(spacing: 5) {
                    if handleStyle != .none {
                        HStack {
                            Spacer()
                            TrayHideButton(style: handleStyle, hide: { app.hideShelf() }, resize: { app.resizeTray(to: $0) }).frame(width: 104, height: 24)
                                .opacity(pointerInside ? 1 : 0)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .help("Drag the handle to set shelf height; click or swipe down to hide")
                    }
                    if shots.isEmpty {
                        Text("No recent captures").font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).frame(height: 50)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    } else if arrangement == .packed { packed }
                    else { filmstrip }
                }
            }
        }.padding(3).frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(ImageFileDrop(store: store))
            .background {
                if !tray.collapsed {
                    Color.black.opacity(0.01).background(TraySwipeCapture(progress: { _ in }, commit: { _ in }, collapse: downwardAction, advance: advanceFilm, horizontalActions: false))
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in
                pointerInside = inside
                guard arrangement == .packed, !tray.collapsed else { return }
                if inside && !shots.isEmpty { tray.hold(shots) }
                if !inside && !browsingPacked { tray.latest() }
            }
            .onChange(of: shots.map(\.id)) { _ in
                if app.shelf?.isVisible == true { app.presentTray() }
            }
    }
}
struct TrayThumbnail: View {
    @ObservedObject var store: ShotStore
    let shot: Shot
    @ObservedObject var tray: TrayState
    let app: AppDelegate
    @State private var hovering = false
    let downwardAction: (() -> Void)?
    var advance: (() -> Void)? = nil
    @State private var swipeOffset: CGFloat = 0
    var body: some View {
        let size = TrayLayout.imageSize(store.imageURL(shot))
        Thumbnail(url: store.imageURL(shot), transparent: true)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 2)
            .overlay {
                if abs(swipeOffset) > 12 {
                    Label(swipeOffset < 0 ? "Archive" : "Trash", systemImage: swipeOffset < 0 ? "archivebox" : "trash")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(swipeOffset < 0 ? Color.black.opacity(0.8) : Color.red.opacity(0.9), in: Capsule())
                        .allowsHitTesting(false)
                }
            }
            .offset(x: swipeOffset)
            .background(TraySwipeCapture(progress: { swipeOffset = $0 }, commit: { performSwipe($0) }, collapse: downwardAction, advance: advance))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .onTapGesture { open() }
            .onDrag { store.dragProvider(shot) }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 5) {
                    action("doc.on.doc", label: "Copy screenshot") { store.copyImage(shot) }
                    action("arrow.up.right", label: "Open screenshot") { open() }
                    action("xmark", label: "Dismiss screenshot") { tray.dismiss(shot.id); app.presentTray() }
                }.padding(4).opacity(hovering && size.width >= 94 && size.height >= 32 ? 1 : 0)
                    .allowsHitTesting(hovering && size.width >= 94 && size.height >= 32)
                    .accessibilityHidden(!hovering || size.width < 94 || size.height < 32)
            }
            .onHover { inside in if hovering != inside { hovering = inside } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Screenshot, \(shot.created.formatted(date: .abbreviated, time: .shortened))")
            .accessibilityAction(named: Text("Open")) { open() }
            .accessibilityAction(named: Text("Copy")) { store.copyImage(shot) }
            .accessibilityAction(named: Text("Archive")) { performSwipe(.archive) }
            .accessibilityAction(named: Text("Move library copy to Trash")) { performSwipe(.trash) }
            .contextMenu {
                Button("Copy image") { store.copyImage(shot) }
                Button("Open") { open() }
                ShotActions(shot: shot, app: app)
                Button("Archive from tray") { performSwipe(.archive) }
                Button("Move library copy to Trash") { performSwipe(.trash) }
                Divider()
                Button("Hide all") { app.hideShelf() }
            }

    }
    func performSwipe(_ action: TraySwipeAction) {
        switch action {
        case .archive: tray.dismiss(shot.id)
        case .trash:
            store.trash(shot)
            if store.shots.contains(where: { $0.id == shot.id }) { app.showLibrary(); return }
        }
        app.presentTray()
    }
    func open() { store.selected = shot.id; app.showLibrary(); app.hideShelf() }
    func action(_ icon: String, label: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 11, weight: .medium))
                .frame(width: 25, height: 25).background(.regularMaterial, in: Circle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
struct SettingsView: View {
    let app: AppDelegate
    @AppStorage("trayHeightFraction") private var trayHeightFraction = 0.8
    @AppStorage("trayArrangement") private var arrangement = TrayArrangement.packed
    @AppStorage("trayHandleStyle") private var handleStyle = TrayHandleStyle.line
    @AppStorage("floatingEnabled") private var floating = true
    @AppStorage("showPreview") private var preview = true
    @AppStorage("watchFolder") private var folder = ""
    @AppStorage(AppDelegate.agentAccessKey) private var agentAccess = false
    @AppStorage("claudePath") private var claudePath = ""
    @StateObject private var login = LoginItemController()
    @State private var nativeThumbnail = UserDefaults(suiteName: "com.apple.screencapture")?.object(forKey: "show-thumbnail") as? Bool ?? true
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("ShotShelf settings").font(.title2.weight(.semibold))
            CaptureShortcutSettings(shortcuts: app.captureShortcuts)
            Divider()
            Toggle("Launch at login", isOn: Binding(get: { login.enabled }, set: { login.setEnabled($0) }))
            if let message = login.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if login.requiresApproval { Button("Open Login Items settings") { login.openSettings() } }
            Toggle("Enable floating screenshots", isOn: $floating)
                .onChange(of: floating) { if !$0 { app.imageWindows.closeReferences() } }
            Toggle("Show persistent screenshot tray after capture", isOn: $preview)
            Picker("Tray layout", selection: $arrangement) {
                ForEach(TrayArrangement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).onChange(of: arrangement) { _ in
                app.tray.latest()
                if app.shelf?.isVisible == true { app.presentTray() }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Maximum shelf height")
                    Spacer()
                    Text("\(Int(trayHeightFraction * 100))% of screen").foregroundStyle(.secondary)
                }
                Slider(value: $trayHeightFraction, in: 0.25...1, step: 0.05)
                    .accessibilityLabel("Maximum shelf height")
                Text("Packed rows grow with your screenshots, then scroll. Drag the tray handle to adjust the limit.")
                    .font(.caption).foregroundStyle(.secondary)
            }.onChange(of: trayHeightFraction) { _ in
                if app.shelf?.isVisible == true { app.presentTray() }
            }
            HStack {
                Text("Handle on hover")
                Spacer()
                ForEach(TrayHandleStyle.allCases, id: \.self) { style in
                    Button { handleStyle = style } label: {
                        VStack(spacing: 2) {
                            Image(nsImage: style.image).frame(height: 14)
                            Text(style.rawValue).font(.caption)
                        }.frame(width: 49, height: 36)
                            .background(handleStyle == style ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).accessibilityLabel(style.rawValue)
                        .accessibilityAddTraits(handleStyle == style ? .isSelected : [])
                }
            }.onChange(of: handleStyle) { _ in
                if app.shelf?.isVisible == true { app.presentTray() }
            }
            Toggle("Also show macOS’s temporary thumbnail", isOn: $nativeThumbnail)
                .onChange(of: nativeThumbnail) { enabled in
                    let preferences = UserDefaults(suiteName: "com.apple.screencapture")
                    preferences?.set(enabled, forKey: "show-thumbnail")
                    preferences?.synchronize()
                }
            Text("Turn the macOS thumbnail off to use just the persistent ShotShelf tray.").font(.caption).foregroundStyle(.secondary)
            Text("⌘⇧4 still uses the Mac screenshot tool. Open the shelf with ⌘⇧2 or the menu bar icon.").foregroundStyle(.secondary)
            Divider()
            Text("Screenshot folder").font(.headline)
            Text(folder.isEmpty ? app.screenshotFolder.path : folder).font(.caption).textSelection(.enabled)
            Button("Choose folder…") { app.chooseFolder() }
            Text("Choose the same folder as Screenshot → Options → Save to. Only new screenshots are collected. Import existing images from the library.").font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("Allow local agent access", isOn: $agentAccess)
                .onChange(of: agentAccess) { app.configureAgentAccess($0) }
            Text("Allow programs running under your Mac account to capture windows, control agent recordings, and search your library through ShotShelf.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("Optional AI").font(.headline)
            TextField("Claude executable path (auto-detected when blank)", text: $claudePath).textFieldStyle(.roundedBorder)
            Text("AI is never automatic. Describe and Ask send the selected image, its notes and recent questions to Claude. Text recognition, tags, search and collages work locally without AI.").font(.caption).foregroundStyle(.secondary)
            Button("Show library files") { NSWorkspace.shared.open(app.store.root) }
        }.padding(28).frame(width: 470)
    }
}
