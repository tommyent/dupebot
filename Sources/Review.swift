import SwiftUI
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct DeletionSheet: View {
    @EnvironmentObject private var model: Library
    let review: DeletionReview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Trash was unavailable", systemImage: "exclamationmark.triangle.fill")
                .font(.title2.bold()).foregroundStyle(.orange)
            Text("Already in Trash: \(review.trashed)   ·   Remaining exact copies: \(review.files.count)")
            Text("Permanent deletion cannot be undone. Each file below will be compared with its kept copy again. Cancel leaves these files in place.")
                .fixedSize(horizontal: false, vertical: true)
            List(review.files) { pair in
                VStack(alignment: .leading, spacing: 5) {
                    Text("Delete").bold().foregroundStyle(.red)
                    Text(verbatim: pair.file.path).textSelection(.enabled)
                    Text("Keep").bold().foregroundStyle(.green)
                    Text(verbatim: pair.keeper.path).textSelection(.enabled)
                    HStack {
                        Text(verbatim: pair.reason).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Show in Finder") { reveal(pair.file) }
                    }
                }.padding(.vertical, 6)
            }
            HStack {
                Text(bytes(review.files.reduce(0) { $0 &+ $1.file.size })).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { model.resolve(review, delete: false) }
                    .keyboardShortcut(.cancelAction)
                Button("Delete Permanently", role: .destructive) { model.resolve(review, delete: true) }
                    .tint(.red)
            }
        }.padding(20).frame(width: 570, height: 438)
    }
}

private func reveal(_ file: Item) {
    NSWorkspace.shared.activateFileViewerSelecting([file.url])
}

struct FileReview: View {
    @EnvironmentObject private var model: Library
    let rows: [Cluster]
    @Binding var preview: URL?
    let editingFilter: Bool
    private var selection: Identity? { model.page.active }
    @FocusState private var focused: Bool

    var body: some View {
        let index = rows.firstIndex { $0.id == selection } ?? 0
        let row = rows[index]
        let position = row.items.firstIndex { $0.id == model.page.positions[row.id] } ?? 0
        let file = row.items[position]
        let kind = model.page.readOnly ? row.kind : Kind.classify(file)
        return HStack(spacing: 0) {
            ScrollViewReader { reader in
                List(rows, selection: Binding(get: { selection }, set: { value in
                    if let value, rows.contains(where: { $0.id == value }) { model.page.active = value }
                })) { set in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: set.items[0].name).lineLimit(1).truncationMode(.middle)
                        let count = set.items.lazy.filter { model.selected.contains($0.id) }.count
                        Text(model.canMove ? "\(count) of \(set.items.count) selected" : "\(set.items.count) matches")
                            .font(.caption).foregroundStyle(.secondary)
                        if model.mode == .exact && model.canMove {
                            Text("\(bytes(set.bytes - set.items[0].size)) in extra copies")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 5).tag(set.id).id(set.id)
                }.listStyle(.inset).focused($focused)
                .onAppear { if let selection { reader.scrollTo(selection, anchor: .center) } }
                .onChange(of: selection) { id in if let id { reader.scrollTo(id) } }
            }.frame(minWidth: 158, idealWidth: 212, maxWidth: 240)
            Divider()
            VStack(spacing: 8) {
                HStack {
                    Text("Set \(index + 1) of \(rows.count)   ·   File \(position + 1) of \(row.items.count)")
                        .font(.caption).monospacedDigit()
                    Spacer()
                    Text("↑↓ Sets   ←→ Files   Space Preview").font(.caption).foregroundStyle(.secondary)
                }
                InlinePreview(file: file, kind: kind).id(file.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle()).onTapGesture { focused = true }
                    .contextMenu { actions(file) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: file.name).bold().lineLimit(1).truncationMode(.middle)
                    Text(verbatim: (file.path as NSString).deletingLastPathComponent)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    HStack {
                        if kind != .app { Text(bytes(file.size)) }
                        Text(Date(timeIntervalSince1970: Double(file.modified.tv_sec)), style: .date)
                        Spacer()
                        Button("Quick Look") { preview = file.url }
                        Button("Show in Finder") { reveal(file) }
                    }.controlSize(.small).font(.caption)
                }.help(file.path)
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 6) {
                            ForEach(row.items.indices, id: \.self) { i in
                                let member = row.items[i]
                                Button {
                                    model.page.positions[row.id] = member.id
                                    focused = true
                                } label: {
                                    VStack(spacing: 3) {
                                        Group {
                                            if !model.page.readOnly && Kind.classify(member) == .image {
                                                FileImage(file: member, side: 150)
                                            } else {
                                                FileIcon(file: member, kind: model.page.readOnly ? row.kind : Kind.classify(member))
                                            }
                                        }.frame(width: 86, height: 41)
                                        Text(verbatim: member.name).lineLimit(1).truncationMode(.middle).font(.caption2)
                                    }.padding(5).frame(width: 98)
                                        .background(i == position ? Color.accentColor.opacity(0.24) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                                        .overlay { if i == position { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 2) } }
                                        .overlay(alignment: .topTrailing) {
                                            if model.selected.contains(member.id) {
                                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .blue)
                                            } else if model.isProtected(member) {
                                                Image(systemName: "lock.fill").foregroundStyle(.green)
                                            }
                                        }
                                }.buttonStyle(.plain).help(member.path).id(member.id)
                                    .contextMenu { actions(member) }
                            }
                        }
                    }.frame(height: 77)
                        .onAppear { reader.scrollTo(file.id, anchor: .center) }
                        .onChange(of: file.id) { id in reader.scrollTo(id, anchor: .center) }
                }
                if model.canMove { controls(row, file) }
            }.frame(minWidth: 355, maxWidth: .infinity).padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(ArrowKeys(step: step))
        .onAppear {
            if !editingFilter { focused = true }
        }
        .onChange(of: file.id) { _ in if preview != nil { preview = file.url } }
    }

    private func step(_ offset: Int) {
        guard let row = rows.first(where: { $0.id == selection }) ?? rows.first else { return }
        guard !model.busy else { return }
        let position = row.items.firstIndex { $0.id == model.page.positions[row.id] } ?? 0
        if offset == 0 {
            preview = preview == nil ? row.items[position].url : nil
        } else if row.items.indices.contains(position + offset) {
            model.page.positions[row.id] = row.items[position + offset].id
        }
    }

    @ViewBuilder private func actions(_ file: Item) -> some View {
        Button("Show in Finder") { reveal(file) }
        Button("Quick Look") { preview = file.url }
    }

    private func controls(_ row: Cluster, _ file: Item) -> some View {
        let others = row.items.filter { $0.id != file.id }
        let last = others.allSatisfy { model.selected.contains($0.id) }
        let count = others.filter { !model.isProtected($0) }.count
        return HStack {
            Toggle(model.isProtected(file) ? "Protected" : last ? "Keep" : "Select", isOn: Binding(
                get: { model.selected.contains(file.id) },
                set: { on in
                    if on { model.selected.insert(file.id) } else { model.selected.remove(file.id) }
                    focused = true
                }
            )).disabled(last || model.isProtected(file))
            Spacer()
            Button("Reset set") {
                model.selected.subtract(row.items.map(\.id))
                focused = true
            }.disabled(!row.items.contains { model.selected.contains($0.id) })
            if model.mode == .exact {
                Button(count == 1 ? "Keep this, select 1 other" : "Keep this, select \(count) others") {
                    model.keep(file, in: row)
                    focused = true
                }.disabled(count == 0).buttonStyle(.borderedProminent)
            }
        }.controlSize(.small)
    }
}

// The native list consumes horizontal arrows, and hidden shortcut buttons stopped firing after a rescan.
// So read them before the window does, but only in this window and never from text fields or sheets.
struct ArrowKeys: NSViewRepresentable {
    let step: (Int) -> Void

    static func offset(_ event: NSEvent, responder: NSResponder?, sheet: Bool) -> Int? {
        guard !sheet, !(responder is NSText),
              event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        switch event.keyCode {
        case 49: return event.isARepeat ? nil : 0
        case 123: return -1
        case 124: return 1
        default: return nil
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.step = step }
    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }

    final class Watcher: NSView {
        var step: (Int) -> Void = { _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      let offset = ArrowKeys.offset(event, responder: window.firstResponder, sheet: window.attachedSheet != nil)
                else { return event }
                self.step(offset)
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct FileImage: View {
    let file: Item
    let side: Int
    @State private var image: CGImage?
    @State private var loaded: Identity?
    private static let thumbnails = ImageReader()
    private static let previews = ImageReader()

    var body: some View {
        Group {
            if loaded != file.id {
                ProgressView().controlSize(.small)
            } else if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "doc").font(.title).foregroundStyle(.secondary)
            }
        }
        .task(id: file.id) {
            let item = file, limit = side
            guard UTType(filenameExtension: (item.name as NSString).pathExtension)?.conforms(to: .image) == true else {
                image = nil
                loaded = item.id
                return
            }
            let reader = limit > 150 ? Self.previews : Self.thumbnails
            let result = await reader.load(item, side: limit)
            guard !Task.isCancelled else { return }
            image = result
            loaded = item.id
        }
    }
}

// Separate serial readers keep queued thumbnails from blocking the active preview.
actor ImageReader {
    func load(_ item: Item, side: Int) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true]
        if let source = CGImageSourceCreateWithURL(item.url as CFURL, nil), !Task.isCancelled,
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return image }
        guard !Task.isCancelled else { return nil }
        // Image I/O can't read SVG. Quick Look can.
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: side, height: side),
                                                   scale: 1, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }
}
