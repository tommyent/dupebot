import SwiftUI
import QuickLook

extension Mode {
    var title: String {
        switch self {
        case .exact: "Exact copies"
        case .name: "Same name"
        case .fuzzy: "Similar names"
        case .size: "Same size"
        case .images: "Similar images"
        case .audio: "Similar audio"
        case .apps: "App versions"
        }
    }
    var icon: String {
        switch self {
        case .exact: "doc.on.doc"
        case .name: "textformat"
        case .fuzzy: "character.magnify"
        case .size: "internaldrive"
        case .images: "photo.on.rectangle"
        case .audio: "waveform"
        case .apps: "app.dashed"
        }
    }
    var hint: String {
        switch self {
        case .exact: "Compares file contents, even when names differ."
        case .name: "Matches the full filename, including case and extension."
        case .fuzzy: "Ignores case, accents, spacing, punctuation and copy suffixes."
        case .size: "Checks sizes without reading contents. Review each match."
        case .images: "Compares layout and color in image thumbnails."
        case .audio: "Compares duration and short samples across each track."
        case .apps: "Finds apps sharing a bundle ID. Review in Finder."
        }
    }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

struct Cluster: Identifiable {
    let items: [Item]
    let bytes: Int64
    var id: Identity { items[0].id }
    init(_ group: [Item]) {
        items = group.sorted {
            if $0.modified.tv_sec != $1.modified.tv_sec { return $0.modified.tv_sec < $1.modified.tv_sec }
            if $0.name.count != $1.name.count { return $0.name.count < $1.name.count }
            return $0.path < $1.path
        }
        bytes = group.reduce(0) { $0 &+ $1.size }
    }
}

struct Issue: Identifiable {
    let id = UUID()
    let file: URL?
    let message: String
}

struct DeletionReview: Identifiable {
    let id = UUID()
    let files: [TrashRefusal]
    let trashed: Int
}

@MainActor final class Library: ObservableObject {
    @Published var roots = [String]()
    @Published var mode = Mode.exact
    @Published var groups = [Cluster]()
    @Published var selected = Set<Identity>()
    @Published var scanner: Progress?
    @Published var moving = false
    @Published var status = ""
    @Published var errors = [Issue]()
    @Published var moves = [Relocation]()
    @Published private(set) var deletionReview: DeletionReview?
    @Published var monitoring = false
    @Published var ignored = UserDefaults.standard.stringArray(forKey: "ignored") ?? [] {
        didSet { UserDefaults.standard.set(ignored, forKey: "ignored") }
    }
    @Published var protected = UserDefaults.standard.stringArray(forKey: "protected") ?? [] {
        didSet { UserDefaults.standard.set(protected, forKey: "protected") }
    }
    @Published var minimum = UserDefaults.standard.integer(forKey: "minimum") {
        didSet { UserDefaults.standard.set(minimum, forKey: "minimum") }
    }
    @Published var extensions = UserDefaults.standard.string(forKey: "extensions") ?? "" {
        didSet { UserDefaults.standard.set(extensions, forKey: "extensions") }
    }
    var busy: Bool { scanner != nil || moving || deletionReview != nil }
    func clear() {
        groups = []; selected = []; status = ""; errors = []; monitoring = false
    }
    func add(_ urls: [URL]) {
        guard !busy else { return }
        clear()
        for url in urls where url.isFileURL && !roots.contains(url.path) { roots.append(url.path) }
    }
    func choose(_ action: @escaping ([URL]) -> Void, multiple: Bool = true, files: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.allowsMultipleSelection = multiple
        panel.canCreateDirectories = !multiple
        panel.begin { if $0 == .OK { action(panel.urls) } }
    }
    func scan(automatic: Bool = false) {
        guard !busy, !roots.isEmpty else { return }
        let progress = Progress(totalUnitCount: -1)
        scanner = progress
        let locations = roots, method = mode
        let excluded = extensions.lowercased().split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        let opts = Options(minimum: Int64(min(1_000_000_000, max(0, minimum))) * 1024, ignored: Set(ignored), extensions: Set(excluded))
        let previous = automatic ? Set(groups.flatMap { $0.items.map(\.id) }) : []
        groups = []; selected = []; errors = []; status = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let start = Date()
            let result = ScannerEngine(progress: progress).run(roots: locations, mode: method, options: opts)
            let rows = result.groups.map(Cluster.init).sorted { $0.bytes > $1.bytes }
            let elapsed = String(format: "%.2f s", Date().timeIntervalSince(start))
            DispatchQueue.main.async {
                guard self.scanner === progress else { return }
                self.scanner = nil
                if progress.isCancelled { self.status = "Scan stopped"; return }
                self.groups = rows
                self.errors = result.errors.map { Issue(file: nil, message: $0) }
                self.status = "\(result.count.formatted()) scanned   ·   \(rows.count.formatted()) \(rows.count == 1 ? "group" : "groups")   ·   \(elapsed)"
                if automatic && rows.contains(where: { $0.items.contains { !previous.contains($0.id) } }) {
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }
        }
    }
    func isProtected(_ item: Item) -> Bool {
        guard !protected.isEmpty else { return false }
        let key = pathKey(item.path)
        return protected.contains { isPath(key, within: pathKey($0)) }
    }
    func select(_ rows: [Cluster], newest: Bool) {
        guard mode == .exact else { return }
        var ids = Set<Identity>()
        for row in rows {
            let keeper = row.items.first(where: isProtected) ?? (newest ? row.items.last! : row.items[0])
            for file in row.items where file.id != keeper.id && !isProtected(file) { ids.insert(file.id) }
        }
        selected = ids
    }

    func keep(_ file: Item, in group: Cluster) {
        guard !busy, mode == .exact, group.items.contains(where: { $0.id == file.id }) else { return }
        var next = selected.subtracting(group.items.map(\.id))
        for other in group.items where other.id != file.id && !isProtected(other) {
            next.insert(other.id)
        }
        selected = next
    }

    func cleanup(to destination: URL?) {
        guard !busy, mode != .apps, mode == .exact || destination != nil else { return }
        var pairs = [(Item,Item)]()
        for group in groups {
            guard let keep = group.items.first(where: { !selected.contains($0.id) }) else { return }
            for item in group.items where selected.contains(item.id) && !isProtected(item) {
                pairs.append((item, keep))
            }
        }
        guard pairs.count == selected.count, !pairs.isEmpty else { return }
        let exact = mode == .exact
        moving = true; monitoring = false
        let jobs = pairs
        DispatchQueue.global(qos: .userInitiated).async {
            var completed = [Relocation]()
            var failures = [Issue]()
            var refused = [TrashRefusal]()
            for (file, keeper) in jobs {
                do { completed.append(try Cleanup.move(file, keeping: keeper, exact: exact, folder: destination)) }
                catch let refusal as TrashRefusal { refused.append(refusal) }
                catch {
                    failures.append(Issue(file: file.url, message: error.localizedDescription))
                }
            }
            self.finish(completed, failures: failures, undo: false, refused: refused)
        }
    }

    func resolve(_ review: DeletionReview, delete: Bool) {
        guard deletionReview?.id == review.id else { return }
        deletionReview = nil
        guard delete, mode == .exact else {
            errors += review.files.map { Issue(file: $0.file.url, message: $0.reason) }
            status = "\(review.trashed) trashed   ·   \(review.files.count) left in place"
            return
        }
        moving = true
        let protectedPaths = protected
        DispatchQueue.global(qos: .userInitiated).async {
            var skipped = [Issue]()
            for refusal in review.files {
                do { try Cleanup.deleteConfirmed(refusal, protected: protectedPaths) }
                catch { skipped.append(Issue(file: refusal.file.url, message: error.localizedDescription)) }
            }
            let failures = skipped
            DispatchQueue.main.async {
                self.errors += failures
                self.status = "\(review.trashed) trashed   ·   \(review.files.count - failures.count) permanently deleted   ·   \(failures.count) skipped"
                self.moving = false
            }
        }
    }
    func restore() {
        guard !busy else { return }
        moving = true; monitoring = false
        let history = moves
        DispatchQueue.global(qos: .userInitiated).async {
            var failed = [Relocation]()
            var errors = [Issue]()
            for entry in history.reversed() {
                do { try Cleanup.restore(entry) }
                catch { failed.append(entry); errors.append(Issue(file: entry.destination, message: error.localizedDescription)) }
            }
            self.finish(failed, failures: errors, undo: true)
        }
    }
    nonisolated private func finish(_ records: [Relocation], failures: [Issue], undo: Bool, refused: [TrashRefusal] = []) {
        DispatchQueue.main.async {
            self.moving = false
            self.clear()
            let count = undo ? self.moves.count - records.count : records.count
            self.moves = undo ? records : self.moves + records
            self.errors = failures
            self.status = "\(count) \(undo ? "restored" : "moved")   ·   Scan again to refresh"
            if !refused.isEmpty {
                self.deletionReview = DeletionReview(files: refused, trashed: count)
            }
        }
    }
}
