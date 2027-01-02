import SwiftUI
import AudioToolbox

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
        case .fuzzy: "text.magnifyingglass"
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
        case .images: "Finds the same picture resized, saved again or slightly edited."
        case .audio: "Finds the same recording in another format or quality."
        case .apps: "Finds apps sharing a bundle ID. Review in Finder."
        }
    }
}

// Finder's own sounds. macOS plays them at the alert volume, and not at all when interface sounds are turned off.
func playSound(_ name: String) {
    let folder = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/"
    var id: SystemSoundID = 0
    guard AudioServicesCreateSystemSoundID(URL(fileURLWithPath: folder + name + ".aif") as CFURL, &id) == noErr else { return }
    AudioServicesPlaySystemSoundWithCompletion(id) { AudioServicesDisposeSystemSoundID(id) }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

enum Kind: String, CaseIterable {
    case all = "All files", image = "Images", document = "Documents", code = "Source code"
    case archive = "Archives", audio = "Audio", video = "Video", other = "Other"
    case folder = "Folders", app = "Applications"

    var icon: String {
        switch self {
        case .all: "square.stack.3d.up"
        case .image: "photo"
        case .document: "doc.text"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .archive: "archivebox"
        case .audio: "music.note"
        case .video: "film"
        case .other: "doc"
        case .app: "app.dashed"
        case .folder: "folder"
        }
    }

    static func classify(_ item: Item) -> Kind {
        switch (item.name as NSString).pathExtension.lowercased() {
        case "png","jpg","jpeg","tif","tiff","heic","heif","bmp","dng","webp","avif","gif","svg","psd","ico","jfif","heics","jp2","jxl","tga","raw","cr2","cr3","crw","nef","nrw","arw","srf","raf","orf","rw2","pef","srw": .image
        case "txt","md","log","rtf","pdf","csv","tsv","doc","docx","xls","xlsx","ppt","pptx","odt","ods","epub","pages","key","numbers": .document
        case "swift","rs","go","py","c","cpp","hpp","h","cs","m","mm","sh","bash","zsh","pl","java","kt","js","jsx","ts","tsx","css","html","json","toml","rb","xml","yml","yaml","sql","php","lua","dart","vue": .code
        case "zip","zipx","7z","tar","gz","bz2","rar","xz","tgz","zst","dmg","jar","cbz": .archive
        case "mp3","m4a","m4b","m4r","opus","ogg","oga","caf","aiff","aif","aifc","aac","flac","wav","wma","alac": .audio
        case "mp4","mkv","mov","webm","m4v","avi","wmv","mpg","mpeg","mts","m2ts","3gp","flv","vob": .video
        default: .other
        }
    }
}

extension Item {
    // FAT drives round a date down to an even second, so a copy on a stick would seem older than its original.
    var age: Int { modified.tv_sec / 2 }
}

struct Totals {
    var count = 0
    var size: Int64 = 0
}

struct ScanPage {
    var original = [Cluster]()
    var removed = Set<Identity>()
    var groups = [Cluster]()
    var totals = [Kind: Totals]()
    var visible = [Cluster]()
    var selected = Set<Identity>()
    var active: Identity?
    var positions = [Identity: Identity]()
    var status = ""
    var scanned = false
    var errors = [Issue]()
    var search = ""
    var ext = ""
    var kind = Kind.all
    var location: String?

    var readOnly: Bool { kind == .app || kind == .folder }

    // The set and the copy on screen. The strip, the preview and Quick Look all follow these.
    var current: (row: Cluster, file: Item)? {
        guard let row = visible.first(where: { $0.id == active }) ?? visible.first else { return nil }
        return (row, row.items.first { $0.id == positions[row.id] } ?? row.items[0])
    }
    // Only what is on screen can be moved. Marks in sets that a filter hides wait until they show again.
    var marked: [Item] { selected.isEmpty ? [] : visible.flatMap(\.items).filter { selected.contains($0.id) } }

    mutating func filter() {
        let suffix = ext.trimmingCharacters(in: CharacterSet(charactersIn: "*. ")).lowercased()
        let root = location.map(pathKey)
        visible = groups.filter { row in
            guard kind == .all ? row.kind != .app && row.kind != .folder : row.kind == kind else { return false }
            if search.isEmpty && suffix.isEmpty && root == nil { return true }
            return row.items.contains { item in
                (root.map { isPath(pathKey(item.path), within: $0) } ?? true) &&
                (search.isEmpty || item.path.localizedCaseInsensitiveContains(search)) &&
                (suffix.isEmpty || (item.name as NSString).pathExtension.lowercased() == suffix)
            }
        }
        if !visible.contains(where: { $0.id == active }) { active = visible.first?.id }
    }

    mutating func rebuild() {
        let previous = visible.firstIndex { $0.id == active }
        let old = active
        var affected = Set<String>()
        if !removed.isEmpty {
            for row in original {
                for item in row.items where removed.contains(item.id) {
                    var path = (item.path as NSString).deletingLastPathComponent
                    while !path.isEmpty && path != "/" && affected.insert(path).inserted {
                        path = (path as NSString).deletingLastPathComponent
                    }
                }
            }
        }
        groups = []
        totals = [:]
        for base in original {
            var row = base
            if !removed.isEmpty {
                let kept = base.items.filter { !removed.contains($0.id) && !affected.contains($0.path) }
                guard kept.count > 1 else { continue }
                if kept.count != base.items.count { row = Cluster(kept, kind: base.kind, id: base.id) }
            }
            groups.append(row)
            let size = row.bytes - row.items[0].size
            totals[row.kind, default: Totals()].count += 1
            totals[row.kind, default: Totals()].size &+= size
            if row.kind != .app && row.kind != .folder {
                totals[.all, default: Totals()].count += 1
                totals[.all, default: Totals()].size &+= size
            }
        }
        filter()
        selected.formIntersection(groups.lazy.flatMap { $0.items.map(\.id) })
        // Cleanup in another mode can move the copy a set was going to keep. Ask again for that set.
        for row in groups where row.items.allSatisfy({ selected.contains($0.id) }) {
            selected.subtract(row.items.map(\.id))
        }
        if let previous, old != active, !visible.isEmpty {
            active = visible[min(previous, visible.count - 1)].id
        }
    }
}

struct Cluster: Identifiable {
    let items: [Item]
    let bytes: Int64
    let id: Identity
    let kind: Kind
    init(_ group: [Item]) { self.init(group, kind: nil) }
    init(_ group: [Item], kind: Kind?, id: Identity? = nil) {
        items = group.sorted {
            if $0.age != $1.age { return $0.age < $1.age }
            if $0.name.count != $1.name.count { return $0.name.count < $1.name.count }
            // Folder by folder: in a whole path "Photos copy/" sorts before "Photos/", and the copy would be kept.
            return $0.path.split(separator: "/").lexicographicallyPrecedes($1.path.split(separator: "/"))
        }
        self.id = id ?? items[0].id
        self.kind = kind ?? Kind.classify(items[0])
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
    private var saved = [Mode: ScanPage]()
    @Published var page = ScanPage()
    @Published var mode = Mode.exact {
        didSet {
            guard mode != oldValue else { return }
            saved[oldValue] = page
            page = saved.removeValue(forKey: mode) ?? ScanPage(kind: mode == .apps ? .app : .all)
            monitoring = false
        }
    }
    var groups: [Cluster] { page.groups }
    var selected: Set<Identity> {
        get { page.selected }
        set { page.selected = newValue }
    }
    var status: String {
        get { page.status }
        set { page.status = newValue }
    }
    var errors: [Issue] {
        get { page.errors }
        set { page.errors = newValue }
    }
    var canMove: Bool { !page.readOnly && mode != .apps }
    func hasScan(_ method: Mode) -> Bool {
        method == mode ? page.scanned : saved[method]?.scanned == true
    }
    func setFilter<T>(_ key: WritableKeyPath<ScanPage, T>, _ value: T) {
        var next = page
        next[keyPath: key] = value
        next.filter()
        page = next
    }
    // Counts the whole scan, so the status stays true when a filter changes.
    private var left: String {
        let sets = page.totals[.all]?.count ?? 0
        return "\(sets.formatted()) \(sets == 1 ? "set" : "sets") left"
    }
    func showAll() {
        var next = page
        next.search = ""; next.ext = ""; next.location = nil
        next.kind = mode == .apps ? .app : .all
        next.filter()
        page = next
    }
    @Published var scanner: Progress? { didSet { rest() } }
    @Published var moving = false { didSet { rest() } }
    // Keeps the Mac from going to sleep in the middle of a long scan.
    private var awake: NSObjectProtocol?
    private func rest() {
        guard scanner == nil && !moving, let token = awake else { return }
        ProcessInfo.processInfo.endActivity(token)
        awake = nil
    }
    private func stayAwake(_ reason: String) {
        if awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: reason) }
    }
    @Published private(set) var moves: [Relocation]
    private let journal: Journal?
    init(journal: Journal? = nil) {
        self.journal = journal
        moves = journal?.load() ?? []
        tidy()
    }
    @Published private(set) var deletionReview: DeletionReview?
    @Published var monitoring = false
    // The files that were listed when the window was last in front, once a scan has run behind it.
    private var seen: Set<Item.ID>?
    func look() {
        seen = nil
        NSApp.dockTile.badgeLabel = nil
    }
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
        saved.removeAll()
        page = ScanPage(kind: mode == .apps ? .app : .all)
        monitoring = false
    }
    func add(_ urls: [URL]) {
        guard !busy else { return }
        let count = roots.count
        // A link counts as the folder it leads to, as in Finder.
        let folders = urls.filter(\.isFileURL).map { $0.resolvingSymlinksInPath().path }.filter {
            var folder = ObjCBool(false)
            return FileManager.default.fileExists(atPath: $0, isDirectory: &folder) && folder.boolValue
        }
        for path in folders where !roots.contains(path) { roots.append(path) }
        if roots.count != count { clear() }
        if folders.isEmpty { status = "Only folders can be scanned" }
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
        if !automatic { stayAwake("Scanning") }
        let locations = roots, method = mode
        let excluded = extensions.lowercased().split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "*.")) }
        let options = Options(includeContainers: true, minimum: Int64(min(1_000_000_000, max(0, minimum))) * 1024, ignored: Set(ignored), extensions: Set(excluded))
        let moves = moves, journal = journal
        let previous = automatic ? Set(groups.flatMap { $0.items.map(\.id) }) : []
        DispatchQueue.global(qos: .userInitiated).async {
            let start = Date()
            // Include moves by another open copy of Dupebot and any we couldn't save.
            var opts = options
            for move in Journal.latest(moves + (journal?.load() ?? [])) {
                opts.aside[pathKey(move.destination.path), default: []].append(move.file)
            }
            let result = ScannerEngine(progress: progress).run(roots: locations, mode: method, options: opts)
            var rows = result.groups.map { Cluster($0, kind: method == .apps ? .app : nil) }
            rows += result.folders.map { Cluster($0, kind: .folder) }
            rows += result.applications.map { Cluster($0, kind: .app) }
            rows.sort { $0.bytes == $1.bytes ? $0.items[0].path < $1.items[0].path : $0.bytes > $1.bytes }
            let sorted = rows
            let elapsed = String(format: "%.2f s", Date().timeIntervalSince(start))
            DispatchQueue.main.async {
                guard self.scanner === progress else { return }
                self.scanner = nil
                if progress.isCancelled { self.status = "Scan stopped"; return }
                self.page.scanned = true
                self.page.original = sorted
                self.page.removed.removeAll()
                self.page.selected.removeAll()
                self.page.positions = self.page.positions.filter { previous.contains($0.key) }
                self.page.rebuild()
                self.errors = result.errors.map { Issue(file: nil, message: $0) }
                let sets = self.page.totals[method == .apps ? .app : .all]?.count ?? 0
                self.status = "\(result.count.formatted()) scanned   ·   \(sets.formatted()) \(sets == 1 ? "set" : "sets")   ·   \(elapsed)"
                guard automatic else { return }
                let known = self.seen ?? previous
                // Matching folders repeat files that are counted already.
                let fresh = sorted.filter { $0.kind != .folder && $0.items.contains { !known.contains($0.id) } }
                if NSApp.keyWindow == nil {
                    self.seen = known
                    NSApp.dockTile.badgeLabel = fresh.isEmpty ? nil : fresh.count.formatted()
                }
                if fresh.contains(where: { $0.items.contains { !previous.contains($0.id) } }) { NSApp.requestUserAttention(.informationalRequest) }
            }
        }
    }
    func isProtected(_ item: Item) -> Bool {
        guard !protected.isEmpty else { return false }
        let key = pathKey(item.path)
        return protected.contains { isPath(key, within: pathKey($0)) }
    }
    func select(_ rows: [Cluster], newest: Bool) {
        guard canMove, mode == .exact else { return }
        var ids = selected.subtracting(rows.flatMap { $0.items.map(\.id) })
        for row in rows {
            // Finder gives a copy its original's date. Among equally new files keep the shortest name, not "Fern copy".
            let latest = row.items.last!.age
            let keeper = row.items.first(where: isProtected) ?? (newest ? row.items.first { $0.age == latest }! : row.items[0])
            for file in row.items where file.id != keeper.id && !isProtected(file) { ids.insert(file.id) }
        }
        selected = ids
    }

    func keep(_ file: Item, in group: Cluster) {
        guard !busy, canMove, mode == .exact, group.items.contains(where: { $0.id == file.id }) else { return }
        var next = selected.subtracting(group.items.map(\.id))
        for other in group.items where other.id != file.id && !isProtected(other) {
            next.insert(other.id)
        }
        selected = next
    }

    func cleanup(to destination: URL?) {
        guard !busy, canMove, mode == .exact || destination != nil else { return }
        var pairs = [(Item,[Item])]()
        for group in page.visible where group.kind != .app && group.kind != .folder {
            let keep = group.items.filter { !selected.contains($0.id) }
            guard !keep.isEmpty else { return }
            for item in group.items where selected.contains(item.id) && !isProtected(item) {
                pairs.append((item, keep))
            }
        }
        guard pairs.count == page.marked.count, !pairs.isEmpty else { return }
        let exact = mode == .exact
        moving = true; monitoring = false
        stayAwake("Moving files")
        let jobs = pairs, journal = journal, date = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            var completed = [Relocation]()
            var failures = [Issue]()
            var refused = [TrashRefusal]()
            for (file, kept) in jobs {
                do {
                    let keeper = kept.first(where: Cleanup.current) ?? kept[0]
                    var move = try Cleanup.move(file, keeping: keeper, exact: exact, folder: destination)
                    move.date = date
                    completed.append(move)
                    do { try journal?.append(move) }
                    catch { failures.append(Issue(file: move.destination, message: "Moved, but Restore will forget this file when Dupebot quits. " + error.localizedDescription)) }
                } catch let refusal as TrashRefusal { refused.append(refusal) }
                catch {
                    failures.append(Issue(file: file.url, message: error.localizedDescription))
                }
            }
            if destination == nil && !completed.isEmpty { playSound("move to trash") }
            let moved = completed, problems = failures, left = refused
            DispatchQueue.main.async {
                self.moving = false
                self.selected.subtract(self.page.marked.map(\.id))
                self.updatePages(Set(moved.map { $0.file.id }), restoring: false)
                self.moves = Journal.latest(self.moves + moved)
                self.errors = problems
                self.status = "\(moved.count.formatted()) moved   ·   \(self.left)"
                if !left.isEmpty { self.deletionReview = DeletionReview(files: left, trashed: moved.count) }
            }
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
            var deleted = Set<Identity>()
            for refusal in review.files {
                do {
                    try Cleanup.deleteConfirmed(refusal, protected: protectedPaths)
                    deleted.insert(refusal.file.id)
                }
                catch { skipped.append(Issue(file: refusal.file.url, message: error.localizedDescription)) }
            }
            let failures = skipped, removed = deleted
            if !removed.isEmpty { playSound("empty trash") }
            DispatchQueue.main.async {
                self.updatePages(removed, restoring: false)
                self.errors += failures
                self.status = "\(review.trashed) trashed   ·   \(review.files.count - failures.count) permanently deleted   ·   \(failures.count) skipped"
                self.moving = false
            }
        }
    }
    func restore(_ entries: [Relocation]? = nil) {
        let entries = entries ?? moves
        guard !busy, !entries.isEmpty else { return }
        moving = true; monitoring = false
        stayAwake("Restoring files")
        DispatchQueue.global(qos: .userInitiated).async {
            var movedBack = [Relocation](), lost = Set<String>(), failures = [Issue](), done = Set<String>(), copies = 0
            for entry in entries.reversed() {
                do {
                    if try Cleanup.restore(entry) { copies += 1 } else { movedBack.append(entry) }
                    done.insert(entry.id)
                } catch {
                    if Cleanup.gone(entry) { lost.insert(entry.id) }
                    failures.append(Issue(file: lost.contains(entry.id) ? entry.file.url : entry.destination, message: error.localizedDescription))
                }
            }
            let restored = movedBack.count + copies, same = Set(movedBack.map { $0.file.id }), problems = failures, copied = copies, forget = done.union(lost)
            DispatchQueue.main.async {
                self.moving = false
                self.errors = problems
                self.forget(forget)
                // A copy is a new file, which the results on screen don't know.
                let stale = self.updatePages(same, restoring: true, stale: copied > 0)
                self.status = ["\(restored.formatted()) restored", copied > 0 ? "\(copied.formatted()) also left where they were moved" : "",
                               stale ? "Scan again to refresh" : self.page.scanned ? self.left : ""]
                    .filter { !$0.isEmpty }.joined(separator: "   ·   ")
            }
        }
    }

    private func forget(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        moves.removeAll { ids.contains($0.id) }
        // From the file, not from memory: another Dupebot that is open can have added to it.
        do { if let journal { try journal.replace(journal.load().filter { !ids.contains($0.id) }) } } catch { errors.append(Issue(file: nil, message: error.localizedDescription)) }
    }

    // Drops files that can't come back, such as after emptying the Trash. A sleeping drive can take a while to answer.
    func tidy() {
        let list = moves
        guard !list.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            let lost = Set(list.filter(Cleanup.gone).map(\.id))
            DispatchQueue.main.async {
                // A file moved in the meantime can have taken the place of one that was gone.
                if !self.busy { self.forget(Set(self.moves.filter { lost.contains($0.id) && Cleanup.gone($0) }.map(\.id))) }
            }
        }
    }

    // True when the open page was scanned after the move, or a copy came back as a new file: results can't show it.
    @discardableResult private func updatePages(_ ids: Set<Identity>, restoring: Bool, stale copied: Bool = false) -> Bool {
        guard !ids.isEmpty || copied else { return false }
        func update(_ state: inout ScanPage) -> Bool {
            let stale = restoring && state.scanned && (copied || !ids.isSubset(of: state.removed))
            if !ids.isEmpty {
                if restoring { state.removed.subtract(ids) }
                else { state.removed.formUnion(ids) }
                state.rebuild()
            }
            return stale
        }
        let stale = update(&page)
        for key in Array(saved.keys) where saved[key]?.scanned == true {
            let stale = update(&saved[key]!)
            saved[key]?.status = stale ? "Scan again to refresh" : "Updated after cleanup"
        }
        return stale
    }
}
