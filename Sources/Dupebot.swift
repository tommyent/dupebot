import SwiftUI
import Combine
import QuickLook

@main struct Dupebot: App {
    @StateObject private var library = Library()
    var body: some Scene {
        Window("Dupebot", id: "main") {
            FinderView().environmentObject(library)
        }
        .defaultSize(width: 980, height: 690)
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
    @EnvironmentObject private var model: Library
    @State private var preview: URL?
    @State private var search = ""
    @State private var filter = ""
    @State private var options = false
    @State private var destination: URL?
    @State private var confirm = false
    @State private var problems = false
    @State private var targeted = false
    @State private var warning = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
    @AppStorage("warnOlder") private var warnOlder = true
    private let timer = Timer.publish(every: 300, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 236).background(.thinMaterial)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.mode.title).font(.title.bold())
                        Text(model.mode.hint).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.scanner != nil {
                        Button("Stop") { model.scanner?.cancel() }.controlSize(.large)
                    } else {
                        Button { model.scan() } label: { Label("Scan", systemImage: "magnifyingglass") }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .disabled(model.roots.isEmpty || model.busy)
                    }
                }.padding(20)
                Divider()
                if model.busy {
                    VStack(spacing: 15) {
                        ProgressView()
                        Text(model.moving ? "Updating files…" : model.scanner?.isCancelled == true ? "Waiting for current read to stop…" : "Scanning folders…")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.groups.isEmpty {
                    empty
                } else {
                    results
                }
                Divider()
                footer
            }
        }
        .frame(minWidth: 835, minHeight: 575)
        .overlay { if targeted { RoundedRectangle(cornerRadius: 14).stroke(.tint, lineWidth: 4).allowsHitTesting(false) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.busy else { return false }
            model.add(urls)
            return true
        } isTargeted: { targeted = $0 }
        .quickLookPreview($preview)
        .onReceive(timer) { _ in
            if model.monitoring && model.selected.isEmpty && !options && !confirm && !problems && preview == nil { model.scan(automatic: true) }
        }
        .onChange(of: model.mode) { _ in model.clear(); search = ""; filter = "" }
        .sheet(isPresented: $options) { SettingsView() }
        .sheet(isPresented: $problems) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Items needing attention").font(.title2.bold())
                List(model.errors.indices, id: \.self) { i in Text(model.errors[i]).textSelection(.enabled) }
                Button("Done") { problems = false }.keyboardShortcut(.defaultAction)
            }.padding(20).frame(width: 560, height: 350)
        }
        .alert("Unsupported macOS version", isPresented: Binding(get: { warning && warnOlder }, set: { warning = $0 })) {
            Button("Continue") { warning = false }
            Button("Don’t show again") { warnOlder = false }
        } message: { Text("This preview was built on macOS 27. Some features may be unavailable.") }
        .alert("Move \(model.selected.count) files?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Move", role: .destructive) { model.cleanup(to: destination) }
        } message: {
            Text((model.mode == .exact ? "Each selected file will be compared with a kept copy again." : "These files may have different contents. Only move files you have reviewed.") + "\n\nDestination\n" + (destination?.path ?? "Trash"))
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Find by").font(.headline).foregroundStyle(.secondary)
            ForEach(Mode.allCases, id: \.self) { method in
                Button { model.mode = method } label: {
                    HStack(spacing: 9) {
                        Image(systemName: method.icon).frame(width: 21)
                        Text(method.title)
                        Spacer()
                    }.padding(.horizontal, 9).frame(height: 28)
                        .background(model.mode == method ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(model.mode == method ? Color.white : Color.primary)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider().padding(.vertical, 4)
            HStack {
                Text("Folders").font(.headline).foregroundStyle(.secondary)
                Spacer()
                Button { model.choose(model.add) } label: { Image(systemName: "plus") }.help("Add folders")
            }
            ScrollView {
                ForEach(model.roots, id: \.self) { root in
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(.cyan)
                        Text((root as NSString).lastPathComponent).lineLimit(1).help(root)
                        Spacer()
                        Button { model.roots.removeAll { $0 == root }; model.clear() } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).help("Remove from scan")
                    }.padding(.vertical, 3)
                }
            }
            Toggle("Monitor every 5 min", isOn: $model.monitoring).disabled(model.roots.isEmpty)
                .help("Rescan while this window is open and nothing is selected.")
            Button { options = true } label: { Label("Scan options…", systemImage: "slider.horizontal.3") }
                .buttonStyle(.plain).padding(.top, 6)
        }.padding(16).disabled(model.busy)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 126, height: 126)
            Text(model.roots.isEmpty ? "Drop folders here" : !model.errors.isEmpty ? "Some items couldn’t be read" : model.status.isEmpty ? "Ready to scan" : model.status.contains("groups") ? "No matches found" : model.status)
                .font(.title2.bold()).multilineTextAlignment(.center)
            Text(model.roots.isEmpty ? "Choose folders on this Mac, an external drive or a mounted NAS." : model.errors.isEmpty ? "Use Scan to check the selected folders." : "Review the issues below before relying on this scan.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { model.choose(model.add) } label: { Label("Add Folders…", systemImage: "folder.badge.plus") }
                .controlSize(.large).buttonStyle(.borderedProminent).padding(.top, 4)
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        let rows = search.isEmpty && filter.isEmpty ? model.groups : model.groups.filter { row in
            row.items.contains { (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search)) &&
                (filter.isEmpty || $0.url.pathExtension.lowercased() == filter) }
        }
        let chosen = model.groups.flatMap(\.items).filter { model.selected.contains($0.id) }
        return VStack(spacing: 0) {
            HStack {
                TextField("Filter by name or path", text: $search).textFieldStyle(.roundedBorder)
                TextField("Extension", text: $filter).frame(width: 82).textFieldStyle(.roundedBorder)
                if model.mode == .exact {
                    Menu("Smart Select") {
                        Button("Keep oldest") { model.select(rows, newest: false) }
                        Button("Keep newest") { model.select(rows, newest: true) }
                    }.fixedSize()
                }
                Button("Clear") { model.selected = [] }.disabled(chosen.isEmpty)
            }.padding(12)
            List(rows) { row in
                Section {
                    ForEach(row.items) { file in
                        fileRow(file, row)
                    }
                } header: {
                    Text("\(row.items.count) files   ·   \(model.mode == .exact ? bytes(row.bytes - row.items[0].size) + " in extra copies" : "Review individually")")
                        .font(.headline)
                }
            }.listStyle(.inset)
            if model.mode != .apps {
                Divider()
                HStack {
                    Text("\(chosen.count) selected  ·  \(bytes(chosen.reduce(0) { $0 &+ $1.size }))").monospacedDigit()
                    Spacer()
                    Button("Move to Folder…") {
                        model.choose({ urls in if let url = urls.first { destination = url; confirm = true } }, multiple: false)
                    }.disabled(chosen.isEmpty)
                    if model.mode == .exact {
                        Button("Move to Trash…") { destination = nil; confirm = true }.disabled(chosen.isEmpty)
                    }
                }.padding(12)
            }
        }.onChange(of: search) { _ in model.selected = [] }.onChange(of: filter) { _ in model.selected = [] }
    }

    private func fileRow(_ file: Item, _ row: Cluster) -> some View {
        let checked = model.selected.contains(file.id)
        let last = !checked && row.items.allSatisfy { $0.id == file.id || model.selected.contains($0.id) }
        let protected = model.isProtected(file)
        return HStack(spacing: 10) {
            if model.mode != .apps {
                Toggle("Select file", isOn: Binding(get: { checked }, set: { on in
                    if on { model.selected.insert(file.id) } else { model.selected.remove(file.id) }
                })).labelsHidden().disabled(last || protected)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text((file.path as NSString).deletingLastPathComponent).foregroundStyle(.secondary).font(.caption)
                    .lineLimit(1).truncationMode(.middle)
            }.help(file.path)
            Spacer()
            if protected || last { Text(protected ? "Protected" : "Keep").foregroundStyle(.green).font(.caption.bold()) }
            VStack(alignment: .trailing, spacing: 3) {
                if model.mode != .apps { Text(bytes(file.size)).monospacedDigit() }
                Text(Date(timeIntervalSince1970: Double(file.modified.tv_sec)), style: .date).font(.caption).foregroundStyle(.secondary)
            }
            Button { preview = file.url } label: { Image(systemName: "eye") }.help("Quick Look")
            Button { NSWorkspace.shared.activateFileViewerSelecting([file.url]) } label: { Image(systemName: "magnifyingglass") }.help("Show in Finder")
        }.padding(.vertical, 4).buttonStyle(.borderless)
    }

    private var footer: some View {
        HStack {
            Text(model.status.isEmpty ? "\(model.roots.count) folders" : model.status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if !model.errors.isEmpty {
                Button("\(model.errors.count) issues") { problems = true }.foregroundStyle(.orange)
            }
            if !model.moves.isEmpty {
                Button("Restore \(model.moves.count) moved files") { model.restore() }.disabled(model.busy)
            }
        }.padding(.horizontal, 16).frame(height: 42)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: Library
    @Environment(\.dismiss) private var dismiss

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
                Button("Done") { model.clear(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 520, height: 470)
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
