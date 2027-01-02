import SwiftUI
import Combine
import QuickLook
import QuickLookUI

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    static let library: Library = {
        let library = Library(journal: .standard)
        library.roots = UserDefaults.standard.stringArray(forKey: "roots") ?? []
        return library
    }()
    private var waiting: AnyCancellable?, timer: AnyCancellable?, looked: AnyCancellable?

    func applicationWillFinishLaunching(_ note: Notification) {
        // While an arrow key is held, the animated scrolling of macOS loses the chosen set: each new preview disturbs it.
        UserDefaults.standard.register(defaults: ["NSScrollAnimationEnabled": false])
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        timer = Timer.publish(every: 300, on: .main, in: .common).autoconnect().sink { _ in
            let windows = NSApp.windows.filter { $0.isVisible || $0.isMiniaturized }
            // Marks go with each scan, so they hold one back, but not once the window is closed.
            if Self.library.monitoring && (Self.library.selected.isEmpty || !windows.contains(where: \.canBecomeMain)) &&
                !windows.contains(where: { $0.isSheet || $0 is QLPreviewPanel }) { Self.library.scan(automatic: true) }
        }
        looked = NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification).sink { _ in Self.library.look() }
    }

    // While it monitors, Dupebot stays in the Dock without a window.
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { !Self.library.monitoring }

    // Quitting halfway could leave part of a file on a camera card, or a moved file that Restore doesn't know.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard Self.library.moving else { return .terminateNow }
        waiting = Self.library.$moving.first { !$0 }.receive(on: DispatchQueue.main).sink { _ in app.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

@main struct Dupebot: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    @StateObject private var library = Delegate.library
    var body: some Scene {
        Window(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Dupebot", id: "main") {
            FinderView().environmentObject(library)
        }
        .defaultSize(width: 1080, height: 740)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Folders…") { library.choose(library.add) }.keyboardShortcut("o").disabled(library.busy)
                Button("Scan") { library.scan() }.keyboardShortcut("r").disabled(library.roots.isEmpty || library.busy)
                Button("Stop Scan") { library.scanner?.cancel() }.keyboardShortcut(".").disabled(library.scanner == nil)
            }
        }
    }
}

struct FinderView: View {
    private enum FilterField { case path, ext }
    @FocusState private var editing: FilterField?
    @EnvironmentObject private var model: Library
    @State private var looking = false
    // Quick Look moves between copies itself, so it reads and sets the same position as the strip.
    private var preview: Binding<URL?> {
        Binding(get: { looking ? model.page.current?.file.url : nil }, set: { url in
            guard let url else { looking = false; return }
            guard let row = model.page.current?.row, let file = row.items.first(where: { $0.path == url.path }) else { return }
            model.page.positions[row.id] = file.id
        })
    }
    private func field(_ key: WritableKeyPath<ScanPage, String>) -> Binding<String> {
        Binding(get: { model.page[keyPath: key] }, set: { model.setFilter(key, $0) })
    }
    @State private var options = false
    @State private var destination: URL?
    @State private var confirm = false
    @State private var problems = false
    @State private var restoring = false
    @State private var targeted = false
    @State private var warning = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
    @AppStorage("warnOlder") private var warnOlder = true

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 236).background(.thinMaterial)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(model.page.kind == .folder ? "Matching names and file contents. Review folders in Finder." : model.page.kind == .app ? Mode.apps.hint : model.mode.hint).foregroundStyle(.secondary)
                    Spacer()
                    if model.scanner != nil {
                        Button("Stop") { model.scanner?.cancel() }.controlSize(.large)
                    } else {
                        Button { model.scan() } label: { Label("Scan", systemImage: "magnifyingglass") }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(model.roots.isEmpty || model.busy)
                    }
                }.padding(.horizontal, 20).padding(.vertical, 12)
                Divider()
                if model.scanner != nil && model.groups.isEmpty {
                    if let scanner = model.scanner { ScanStatus(progress: scanner).frame(maxWidth: .infinity, maxHeight: .infinity) }
                } else if model.moving && model.groups.isEmpty {
                    ProgressView("Restoring files…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.groups.isEmpty {
                    empty
                } else {
                    results.id(model.mode).disabled(model.busy)
                        .overlay {
                            if model.busy && model.deletionReview == nil {
                                Group {
                                    if let scanner = model.scanner { ScanStatus(progress: scanner) } else { ProgressView() }
                                }.padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                }
                Divider()
                footer
            }
        }
        .frame(minWidth: 875, minHeight: 595)
        .overlay { if targeted { RoundedRectangle(cornerRadius: 14).stroke(.tint, lineWidth: 4).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.busy else { return false }
            model.add(urls)
            return true
        } isTargeted: { targeted = $0 }
        .quickLookPreview(preview, in: model.page.current?.row.items.map(\.url) ?? [])
        .onChange(of: model.mode) { _ in looking = false; editing = nil }
        .onChange(of: model.roots) { UserDefaults.standard.set($0, forKey: "roots") }
        .onChange(of: model.page.visible.isEmpty) { if $0 { looking = false } }
        .sheet(isPresented: $options) { SettingsView() }
        .sheet(isPresented: $restoring) { RestoreSheet() }
        .sheet(item: Binding(get: { model.deletionReview }, set: { value in
            if value == nil, let active = model.deletionReview { model.resolve(active, delete: false) }
        })) { review in
            DeletionSheet(review: review)
        }
        .sheet(isPresented: $problems) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Items needing attention").font(.title2.bold())
                List(model.errors) { issue in
                    VStack(alignment: .leading, spacing: 5) {
                        if let file = issue.file {
                            Text(verbatim: file.path).textSelection(.enabled)
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        }
                        Text(verbatim: issue.message).textSelection(.enabled)
                    }.padding(.vertical, 4)
                }
                Button("Done") { problems = false }.keyboardShortcut(.defaultAction)
            }.padding(20).frame(width: 560, height: 350)
        }
        .alert("Unsupported macOS version", isPresented: Binding(get: { warning && warnOlder }, set: { warning = $0 })) {
            Button("Continue") { warning = false }
            Button("Don’t show again") { warnOlder = false }
        } message: { Text("Dupebot is made for macOS 27. Some features may be unavailable here.") }
        .alert("Move \(model.page.marked.count == 1 ? "1 file" : "\(model.page.marked.count) files") to \(destination == nil ? "the Trash" : "this folder")?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button(destination == nil ? "Move to Trash" : "Move", role: .destructive) { model.cleanup(to: destination) }
        } message: {
            Text((destination.map { $0.path + "\n\n" } ?? "") + (model.mode == .exact ? "Each marked file will be compared with a kept copy again. Restore Files puts moved files back." : "These files may have different contents. Only move files you have reviewed.") + (model.selected.count > model.page.marked.count ? "\n\nMarked files hidden by filters stay where they are." : ""))
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find by").font(.headline).foregroundStyle(.secondary)
            Picker("Find by", selection: $model.mode) {
                ForEach(Mode.allCases, id: \.self) { method in
                    Label(method.title + (model.hasScan(method) && method != model.mode ? "  •" : ""), systemImage: method.icon).tag(method)
                }
            }.labelsHidden().controlSize(.large).help("A dot marks a saved scan")
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if model.hasScan(model.mode) {
                        Text("Results").font(.headline).foregroundStyle(.secondary).padding(.bottom, 5)
                        ForEach(Kind.allCases, id: \.self) { kind in
                            if kind == .all && model.mode != .apps || model.page.totals[kind] != nil || kind == model.page.kind {
                                let total = model.page.totals[kind] ?? Totals()
                                Button {
                                    model.setFilter(\.kind, kind)
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: kind.icon).frame(width: 18)
                                        Text(kind.rawValue).lineLimit(1)
                                        Spacer(minLength: 2)
                                        Text(model.mode == .exact && kind != .app ? bytes(total.size) : total.count.formatted())
                                            .font(.caption.monospacedDigit()).opacity(0.86)
                                    }.padding(.horizontal, 8).frame(height: 29)
                                        .background(model.page.kind == kind ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
                                        .foregroundStyle(model.page.kind == kind ? Color.white : Color.primary)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).help((total.count == 1 ? "1 set" : "\(total.count) sets") + " · Click to filter results")
                            }
                        }
                        if model.mode == .exact {
                            Text("Size of the extra copies. Folders repeat files counted above. Applications shows how many sets.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                        }
                        Divider().padding(.vertical, 8)
                    }
                    HStack {
                        Text("Scan Locations").font(.headline).foregroundStyle(.secondary)
                        Spacer()
                        Button { model.choose(model.add) } label: { Image(systemName: "plus") }.help("Add folders")
                    }.padding(.bottom, 5)
                    if model.roots.count > 1 && model.hasScan(model.mode) {
                        Text("Click a location to filter sets. Click again to show all locations.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(model.roots, id: \.self) { root in
                        HStack {
                            Button {
                                model.setFilter(\.location, model.page.location == root ? nil : root)
                            } label: {
                                HStack {
                                    Image(systemName: model.page.location == root ? "checkmark.circle.fill" : "folder.fill").foregroundStyle(.cyan)
                                    Text((root as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help(root)
                            Button { NSWorkspace.shared.open(URL(fileURLWithPath: root, isDirectory: true)) } label: {
                                Image(systemName: "arrow.up.forward.square")
                            }.buttonStyle(.plain).help("Open folder in Finder")
                            Button { model.roots.removeAll { $0 == root }; model.clear() } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain).help("Remove from scan and clear cached results")
                        }.padding(.vertical, 5)
                    }
                }
            }
            Divider()
            Toggle("Monitor every 5 min", isOn: $model.monitoring).disabled(model.roots.isEmpty)
                .help("Scans again while nothing is marked. After you close the window, Dupebot stays in the Dock and shows there how many new sets it found.")
            Button { options = true } label: { Label("Scan options…", systemImage: "slider.horizontal.3") }
                .buttonStyle(.plain)
        }.padding(16).disabled(model.busy)
    }

    private var empty: some View {
        // Sets go once one copy is left, so after a cleanup an empty list means the work is done.
        let finished = model.page.scanned && !model.page.removed.isEmpty && !model.status.contains("Scan again")
        return VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 126, height: 126)
            Text(model.roots.isEmpty ? "Drop folders here" : !model.errors.isEmpty ? "Items needing attention" : finished ? "No duplicates left" : model.status.isEmpty ? "Ready to scan" : model.status.contains("scanned") ? "No matches found" : model.status)
                .font(.title2.bold()).multilineTextAlignment(.center)
            Text(model.roots.isEmpty ? "Choose folders on this Mac, an external drive or a mounted NAS." : model.errors.isEmpty ? finished ? "Every set from this scan is down to one copy." : "Use Scan to check the selected folders." : "Open the issues below to review details.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            if model.roots.isEmpty {
                Button { model.choose(model.add) } label: { Label("Add Folders…", systemImage: "folder.badge.plus") }
                    .controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 4)
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        let rows = model.page.visible
        let marked = model.page.marked, hidden = model.selected.count - marked.count
        return VStack(spacing: 0) {
            HStack {
                TextField("Filter by name or path", text: field(\.search)).textFieldStyle(.roundedBorder)
                    .focused($editing, equals: .path)
                TextField("Extension", text: field(\.ext)).frame(width: 82).textFieldStyle(.roundedBorder)
                    .focused($editing, equals: .ext)
                if model.mode == .exact && model.canMove {
                    Menu("Mark All Sets") {
                        Button("Keep the oldest copy, remove the rest") { model.select(rows, newest: false) }
                        Button("Keep the newest copy, remove the rest") { model.select(rows, newest: true) }
                    }.fixedSize().help("Marks every set in this list at once. Nothing moves until you choose Move to Trash.")
                }
                if !model.page.search.isEmpty || !model.page.ext.isEmpty || model.page.location != nil {
                    Button("Reset filters") {
                        model.setFilter(\.search, "")
                        model.setFilter(\.ext, "")
                        model.setFilter(\.location, nil)
                    }
                }
            }.padding(12)
            if rows.isEmpty {
                let left = model.page.totals[model.mode == .apps ? .app : .all]?.count ?? 0
                VStack(spacing: 12) {
                    Text(model.page.search.isEmpty && model.page.ext.isEmpty && model.page.location == nil ? "No duplicates left here" : "No sets match these filters")
                    if left > 0 {
                        Button(left == 1 ? "Show the Other Set" : "Show the Other \(left) Sets") { model.showAll() }
                            .controlSize(.large).buttonStyle(.borderedProminent)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                FileReview(rows: rows, looking: $looking, editingFilter: editing != nil)
            }
            if model.canMove {
                Divider()
                HStack {
                    Text(marked.isEmpty ? "Nothing marked to remove" : "\(marked.count) to remove  ·  \(bytes(marked.reduce(0) { $0 &+ $1.size }))").monospacedDigit()
                    if hidden > 0 { Text("\(hidden) hidden by filters").foregroundStyle(.secondary) }
                    if !model.selected.isEmpty { Button("Unmark All") { model.selected = [] } }
                    Spacer()
                    Button("Move to Folder…") {
                        model.choose({ urls in if let url = urls.first { destination = url; confirm = true } }, multiple: false)
                    }.disabled(marked.isEmpty)
                    if model.mode == .exact {
                        Button("Move to Trash…") { destination = nil; confirm = true }.disabled(marked.isEmpty)
                    }
                }.padding(12)
            }
        }
    }


    private var footer: some View {
        HStack {
            Text(model.status.isEmpty ? (model.roots.count == 1 ? "1 folder" : "\(model.roots.count) folders") : model.status)
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).help(model.status)
            Spacer()
            if !model.errors.isEmpty {
                Button(model.errors.count == 1 ? "1 issue" : "\(model.errors.count) issues") { problems = true }.foregroundStyle(.orange)
            }
            if !model.moves.isEmpty {
                Button("Restore Files…") { model.tidy(); looking = false; restoring = true }.disabled(model.busy)
                    .help("Put files back that Dupebot moved, also from before it was last quit")
            }
        }.padding(.horizontal, 16).frame(height: 42)
    }
}

// What a scan is doing. Reads the counts a few times a second, because they change thousands of times.
struct ScanStatus: View {
    let progress: Progress
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let total = progress.totalUnitCount, done = progress.completedUnitCount
            VStack(spacing: 12) {
                if total > 0 { ProgressView(value: min(1, Double(done) / Double(total))).frame(width: 220) } else { ProgressView() }
                Text(progress.isCancelled ? "Waiting for the current read to stop…"
                     : total > 0 ? progress.localizedDescription : done > 0 ? "\(done.formatted()) files found" : "Looking through folders")
                    .monospacedDigit()
            }
        }
    }
}

struct RestoreSheet: View {
    @EnvironmentObject private var model: Library
    @Environment(\.dismiss) private var dismiss
    // Until something is restored here, the status and the issues are still those of the last scan.
    @State private var restored = false
    private var cleanups: [(date: Date, files: [Relocation])] {
        Dictionary(grouping: model.moves, by: \.date).map { ($0.key, $0.value) }.sorted { $0.date > $1.date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Restore files").font(.title2.bold())
            Text("Puts files back where they were. If another file has taken the name, both stay as they are.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(cleanups, id: \.date) { cleanup in
                    Section {
                        ForEach(cleanup.files) { move in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: move.file.name).lineLimit(1).truncationMode(.middle)
                                    Text(verbatim: (move.file.path as NSString).deletingLastPathComponent)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }.help(move.file.path)
                                Spacer()
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([move.destination]) }
                                Button("Restore") { restored = true; model.restore([move]) }
                            }.controlSize(.small).padding(.vertical, 2)
                        }
                    } header: {
                        HStack {
                            Text(cleanup.date.formatted(date: .abbreviated, time: .shortened) + "   ·   \(cleanup.files.count == 1 ? "1 file" : "\(cleanup.files.count.formatted()) files")   ·   \(bytes(cleanup.files.reduce(0) { $0 &+ $1.file.size }))")
                            Spacer()
                            if cleanup.files.count > 1 { Button("Restore All \(cleanup.files.count)") { restored = true; model.restore(cleanup.files) }.controlSize(.small) }
                        }.padding(.vertical, 3)
                    }
                }
            }.disabled(model.busy).overlay { if model.moving { ProgressView() } }
            if restored, !model.moving, let issue = model.errors.last {
                Text(verbatim: issue.message).font(.callout).foregroundStyle(.orange).lineLimit(2)
            }
            HStack {
                if restored && !model.moving { Text(model.status).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 590, height: 460)
            .onChange(of: model.moves.isEmpty) { if $0 { dismiss() } }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: Library
    @Environment(\.dismiss) private var dismiss
    @State private var original: [String] = []
    private var settings: [String] { [String(model.minimum), model.extensions] + model.ignored + [""] + model.protected }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scan options").font(.title2.bold())
            HStack {
                Text("Minimum size in KB")
                TextField("0", value: $model.minimum, format: .number).frame(width: 120)
            }
            TextField("Ignore extensions, separated by commas", text: $model.extensions)
            Text("Hidden items, empty files, cloud placeholders and known package contents are skipped. For app versions, only the bundle ID is compared.")
                .font(.callout).foregroundStyle(.secondary)
            folders("Ignore during scans", paths: $model.ignored, files: true)
            folders("Always keep", paths: $model.protected, files: false)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 520, height: 470)
            .onAppear { original = settings }
            .onDisappear { if original != settings { model.clear() } }
    }

    private func folders(_ title: String, paths: Binding<[String]>, files: Bool) -> some View {
        VStack {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Add…") {
                    model.choose({ urls in
                        for url in urls where !paths.wrappedValue.contains(url.path) { paths.wrappedValue.append(url.path) }
                    }, files: files)
                }
            }
            List(paths.wrappedValue, id: \.self) { path in
                HStack {
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Button { paths.wrappedValue.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                }
            }
        }
    }
}
