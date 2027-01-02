import Foundation
import Darwin
import CryptoKit

enum Mode: String, CaseIterable {
    case exact, name, fuzzy, size, images, audio, apps
}

struct Identity: Hashable {
    let device: Int32
    let inode: UInt64
}

struct Item: Identifiable {
    let path: String
    let id: Identity
    let size: Int64
    let modified: timespec
    var name: String { String(path.split(separator: "/").last ?? "") }
    var url: URL { URL(fileURLWithPath: path, isDirectory: false) }

    func matches(_ s: stat) -> Bool {
        s.st_mode & S_IFMT == S_IFREG && s.st_dev == id.device && s.st_ino == id.inode &&
        s.st_size == size && s.st_mtimespec.tv_sec == modified.tv_sec &&
        s.st_mtimespec.tv_nsec == modified.tv_nsec
    }

    func read<T>(_ body: (Int32) throws -> T) throws -> T {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, matches(s) else { throw CocoaError(.fileReadUnknown) }
        let result = try body(fd)
        guard fstat(fd, &s) == 0, matches(s) else { throw CocoaError(.fileReadUnknown) }
        return result
    }
}

struct Report {
    var groups: [[Item]] = []
    var folders: [[Item]] = []
    var applications: [[Item]] = []
    var errors: [String] = []
    var count = 0
}

struct Options {
    var includeContainers = false
    var minimum: Int64 = 1
    var ignored: Set<String> = []
    var extensions: Set<String> = []
    // What Dupebot itself moved to a folder, by path key. That is no spare copy, and no reason to remove the one that stayed.
    var aside: [String: [Item]] = [:]
}

// One folder can be written as /private/tmp or /tmp, and in any case on most disks. Compares text only: no disk access.
func pathKey(_ path: String) -> String {
    let alias = ["/private/tmp", "/private/var", "/private/etc"].contains { path == $0 || path.hasPrefix($0 + "/") }
    return (alias ? String(path.dropFirst(8)) : path).lowercased()
}
func isPath(_ key: String, within folder: String) -> Bool { key == folder || key.hasPrefix(folder == "/" ? "/" : folder + "/") }

extension Progress {
    // While a scan looks through folders the total is unknown, and the completed count is the number of files found.
    func begin(_ stage: String, total: Int64) {
        completedUnitCount = 0
        totalUnitCount = total
        localizedDescription = stage
    }
}

final class ScannerEngine {
    private var report = Report()
    private let lock = NSLock()
    let progress: Progress
    init(progress: Progress = Progress(totalUnitCount: -1)) { self.progress = progress }
    private func fail(_ message: String) { lock.withLock { report.errors.append(message) } }

    func run(roots: [String], mode: Mode, options: Options = Options()) -> Report {
        var seen = Set<Identity>()
        var files = [Item]()
        var pending = roots.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path }
        let chosen = Set(pending)
        var online = 0
        let containers = mode == .exact && options.includeContainers
        var tree = FolderIndex()
        var apps = [String: [Item]]()
        let ignored = Set(options.ignored.map(pathKey))
        let capacity = 128 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }
        var attrs = attrlist()
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = ATTR_CMN_RETURNED_ATTRS | attrgroup_t(ATTR_CMN_NAME | ATTR_CMN_DEVID |
            ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
        attrs.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        let packages = Set(["app","bundle","framework","photoslibrary","photolibrary","musiclibrary","migratedphotolibrary","pkg","rtfd","pages","numbers","key","sparsebundle","backupbundle","xcodeproj","xcworkspace","plugin","kext","appex","vst","logicx","fcpbundle","imovielibrary","vmwarevm","band","component","vst3","lrdata","lrlibrary","cocatalog","graffle","oo3","aplibrary","photoboothlibrary","tvlibrary","scriv","dtbase2","textbundle","utm","pvm"])
        while let folder = pending.popLast(), !progress.isCancelled {
            if !ignored.isEmpty {
                let key = pathKey(folder)
                if ignored.contains(where: { isPath(key, within: $0) }) {
                    if chosen.contains(folder) { fail(folder + " — This folder is on the list to ignore in Scan options.") }
                    continue
                }
            }
            let ext = (folder as NSString).pathExtension.lowercased()
            let application = (mode == .apps || containers) && ext == "app"
            if !application && !ext.isEmpty && (packages.contains(ext) ||
                (try? URL(fileURLWithPath: folder, isDirectory: true).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true) {
                if chosen.contains(folder) { fail(folder + Self.package) }
                continue
            }
            let fd = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { fail(folder + " — " + String(cString: strerror(errno))); continue }
            defer { close(fd) }
            // An old "iPhoto Library" has no extension. Finder's own mark on the folder says that it is a package.
            var info = [UInt8](repeating: 0, count: 32)
            if !application && fgetxattr(fd, XATTR_FINDERINFO_NAME, &info, 32, 0, 0) == 32 && info[8] & 0x20 != 0 {
                if chosen.contains(folder) { fail(folder + Self.package) }
                continue
            }
            var dir = stat()
            guard fstat(fd, &dir) == 0 else { fail(folder); continue }
            let directoryID = Identity(device: dir.st_dev, inode: dir.st_ino)
            guard seen.insert(directoryID).inserted else { continue }
            if application {
                if let key = Bundle(path: folder)?.bundleIdentifier {
                    apps[key, default: []].append(Item(path: folder, id: directoryID, size: 0, modified: dir.st_mtimespec))
                } else { fail(folder) }
                continue
            }
            var entryCount = 0
            let prefix = folder == "/" ? "/" : folder + "/"
            while !progress.isCancelled {
                let n = getattrlistbulk(fd, &attrs, buffer, capacity, UInt64(FSOPT_PACK_INVAL_ATTRS))
                if n < 0 { entryCount = -1; fail(folder + " — " + String(cString: strerror(errno))) }
                if n <= 0 { break }
                entryCount += Int(n)
                var offset = 0
                for _ in 0..<n {
                    // Darwin packs returned attributes in bit order on four-byte boundaries.
                    let p = buffer.advanced(by: offset)
                    let length = Int(p.loadUnaligned(as: UInt32.self))
                    offset += length
                    guard length >= 68, offset <= capacity else { fail(folder); break }
                    let returned = p.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                    guard returned.commonattr & attrs.commonattr == attrs.commonattr else { fail(folder); continue }
                    let type = p.loadUnaligned(fromByteOffset: 36, as: UInt32.self)
                    if type != 1 && type != 2 { continue }
                    let ref = p.loadUnaligned(fromByteOffset: 24, as: attrreference_t.self)
                    let start = 24 + Int(ref.attr_dataoffset)
                    guard start >= 0, ref.attr_length > 1, start + Int(ref.attr_length) <= length else { fail(folder); continue }
                    let bytes = UnsafeRawBufferPointer(start: p.advanced(by: start), count: Int(ref.attr_length)-1)
                    let flags = p.loadUnaligned(fromByteOffset: 56, as: UInt32.self)
                    // Finder's own view settings. They don't make a folder's contents different.
                    if bytes.elementsEqual(".DS_Store".utf8) { entryCount -= 1 }
                    if bytes[0] == 46 || flags & UInt32(UF_HIDDEN) != 0 { continue }
                    guard let name = String(bytes: bytes, encoding: .utf8) else { fail(folder); continue }
                    let path = prefix + name
                    if !ignored.isEmpty && ignored.contains(pathKey(path)) { continue }
                    if type == 2 {
                        // Everything in /System/Volumes/Data is also in its usual place, where the lists to ignore and to keep know it.
                        // A scan of the whole startup disk leaves out what belongs to macOS and installed software.
                        if !Self.bins.contains(name) && !["/System", "/Library", "/System/Volumes"].contains(path) { pending.append(path) }
                        continue
                    }
                    if mode == .apps { continue }
                    guard length >= 76, returned.fileattr & attrs.fileattr != 0 else { fail(path); continue }
                    let size = p.loadUnaligned(fromByteOffset: 68, as: Int64.self)
                    if size < max(1, options.minimum) { continue }
                    if !options.extensions.isEmpty && options.extensions.contains((name as NSString).pathExtension.lowercased()) { continue }
                    let modified = p.loadUnaligned(fromByteOffset: 40, as: timespec.self)
                    if !options.aside.isEmpty, let moved = options.aside[pathKey(path)],
                       moved.contains(where: { $0.size == size && $0.modified.tv_sec == modified.tv_sec && $0.modified.tv_nsec == modified.tv_nsec }) { continue }
                    if flags & UInt32(SF_DATALESS) != 0 { online += 1; continue }
                    let id = Identity(device: p.loadUnaligned(fromByteOffset: 32, as: Int32.self),
                                      inode: p.loadUnaligned(fromByteOffset: 60, as: UInt64.self))
                    if seen.insert(id).inserted {
                        files.append(Item(path: path, id: id, size: size, modified: modified))
                    }
                }
            }
            progress.completedUnitCount = Int64(files.count)
            if containers && entryCount >= 0 {
                tree.directories.append((Item(path: folder, id: directoryID, size: 0, modified: dir.st_mtimespec), entryCount))
            }
        }
        if online > 0 { fail(online == 1 ? "1 file is only in the cloud and was skipped." : "\(online.formatted()) files are only in the cloud and were skipped.") }
        report.count = files.count
        if progress.isCancelled { return report }
        switch mode {
        case .exact:
            exact(files)
            if containers && !progress.isCancelled {
                report.folders = tree.matches(report.groups, progress: progress)
                report.applications = apps.values.filter { $0.count > 1 }
            }
        case .apps:
            report.count = apps.values.reduce(0) { $0 + $1.count }
            report.groups = apps.values.filter { $0.count > 1 }
        case .images, .audio:
            let media = Media.find(files, mode: mode, progress: progress)
            report.groups = media.groups
            report.errors += media.errors
            report.count = media.count
        case .name: report.groups = Dictionary(grouping: files, by: \.name).values.filter { $0.count > 1 }
        case .size: report.groups = Dictionary(grouping: files, by: \.size).values.filter { $0.count > 1 }
        case .fuzzy: report.groups = Dictionary(grouping: files, by: { Self.normalized($0.name) }).values.filter { $0.count > 1 }
        }
        return report
    }

    private static let package = " — Dupebot doesn’t look inside packages, such as apps and photo libraries."
    // Where a NAS keeps deleted files and old versions. It clears these out by itself, so a copy there is no spare.
    private static let bins: Set = ["#recycle", "@Recycle", "#snapshot", "@Recently-Snapshot"]
    private static let suffix = try! NSRegularExpression(pattern: #"(?:[ _.-]+copy(?: \d+)?|\s*\(\d{1,3}\))+$"#)
    static func normalized(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")) as NSString
        let stem = folded.deletingPathExtension
        let base = suffix.stringByReplacingMatches(in: stem, range: NSRange(stem.startIndex..., in: stem), withTemplate: "")
        let key = base.filter { $0.isLetter || $0.isNumber }
        return key.isEmpty ? name : key + "." + folded.pathExtension
    }

    // `tick` hears how many bytes were compared and returns false to stop.
    static func identical(_ a: Item, _ b: Item, tick: (Int64) -> Bool = { _ in true }) throws -> Bool {
        guard a.size == b.size, a.id != b.id else { return false }
        return try a.read { x in try b.read { y in try identical(x, y, size: a.size, tick: tick) } }
    }

    static func identical(_ x: Int32, _ y: Int32, size: Int64, tick: (Int64) -> Bool = { _ in true }) throws -> Bool {
        let chunk = Int(min(size, 512 * 1024))
        let lhs = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 8)
        let rhs = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 8)
        defer { lhs.deallocate(); rhs.deallocate() }
        var offset: Int64 = 0
        while offset < size {
            let n = min(chunk, Int(size - offset))
            guard pread(x, lhs, n, offset) == n, pread(y, rhs, n, offset) == n else { throw CocoaError(.fileReadUnknown) }
            if memcmp(lhs, rhs, n) != 0 { return false }
            offset += Int64(n)
            if !tick(Int64(n)) { return false }
        }
        return true
    }

    private func exact(_ files: [Item]) {
        let buckets = Dictionary(grouping: files, by: \.size).values.filter { $0.count > 1 }
        let candidates = buckets.flatMap { $0 }
        progress.begin("Comparing samples", total: Int64(candidates.count))
        var samples = [Data: [Item]]()
        let direct = Int64(8192)
        let workers = min(8, max(1, candidates.count))
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var local = [Data: [Item]]()
            for i in stride(from: worker, to: candidates.count, by: workers) {
                if self.progress.isCancelled { return }
                let file = candidates[i]
                do {
                    let data = try file.read { fd -> Data in
                        let count = file.size <= direct ? Int(file.size) : 64
                        let positions = file.size <= direct ? [Int64(0)] : [0, file.size / 2, file.size - 64]
                        var data = Data(count: count * positions.count)
                        try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                            for (i, pos) in positions.enumerated() {
                                guard pread(fd, bytes.baseAddress!.advanced(by: count*i), count, pos) == count else { throw CocoaError(.fileReadUnknown) }
                            }
                        }
                        // Keep a digest, not the contents: small keys are quick to group and hold no file data in memory.
                        return Data(SHA256.hash(data: data))
                    }
                    local[data, default: []].append(file)
                } catch { self.fail(file.path + " — " + error.localizedDescription) }
                if i % (workers * 128) < workers {
                    self.lock.withLock { self.progress.completedUnitCount += Int64(min(128, (candidates.count - 1 - i) / workers + 1)) }
                }
            }
            self.lock.withLock {
                for (key, items) in local { samples[key, default: []].append(contentsOf: items) }
            }
        }
        let collisions = samples.values.filter { $0.count > 1 }.flatMap { Dictionary(grouping: $0, by: \.size).values.filter { $0.count > 1 } }
        // What is left is counted in bytes: on a network drive a few large files take the most time.
        let bytes = collisions.reduce(Int64(0)) { $0 + ($1[0].size <= direct ? 0 : $1[0].size * Int64($1.count > 8 ? $1.count : $1.count - 1)) }
        if bytes > 0 { progress.begin("Comparing matches in full", total: bytes) }
        func advance(_ n: Int64) { lock.withLock { progress.completedUnitCount += n } }
        DispatchQueue.concurrentPerform(iterations: collisions.count) { index in
            let items = collisions[index]
            if items[0].size <= direct {
                self.lock.withLock { self.report.groups.append(items) }
                return
            }
            // Comparing each file with the first is quickest for a few. Many are hashed once each, side by side.
            func hashed(_ read: @escaping (Int64) -> Void) {
                var sets = [Data: [Item]]()
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: items.count) { i in
                    if self.progress.isCancelled { return }
                    do {
                        let key = try self.digest(items[i], read: read)
                        lock.withLock { sets[key, default: []].append(items[i]) }
                    } catch { self.fail(items[i].path + " — " + error.localizedDescription) }
                }
                self.lock.withLock { self.report.groups.append(contentsOf: sets.values.filter { $0.count > 1 }) }
            }
            if items.count > 8 { return hashed(advance) }
            var sets = [[Item]]()
            for (n, file) in items.enumerated() {
                if self.progress.isCancelled { return }
                var left = sets.isEmpty ? 0 : file.size
                let tick = { (n: Int64) -> Bool in
                    advance(min(n, left))
                    left -= min(n, left)
                    return !self.progress.isCancelled
                }
                do {
                    if let i = try sets.firstIndex(where: { try Self.identical($0[0], file, tick: tick) }) {
                        sets[i].append(file)
                    } else { sets.append([file]) }
                } catch {
                    // Either of the two can be the one that doesn't read. Read each file by itself to tell.
                    advance(left + file.size * Int64(items.count - 1 - n))
                    return hashed { _ in }
                }
                advance(left)
            }
            self.lock.withLock { self.report.groups.append(contentsOf: sets.filter { $0.count > 1 }) }
        }
    }

    private func digest(_ file: Item, read: (Int64) -> Void) throws -> Data {
        try file.read { fd in
            var hash = SHA256()
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            while try autoreleasepool(invoking: {
                if self.progress.isCancelled { throw CancellationError() }
                guard let data = try handle.read(upToCount: 524288), !data.isEmpty else { return false }
                hash.update(data: data)
                read(Int64(data.count))
                return true
            }) {}
            return Data(hash.finalize())
        }
    }
}

// Reuse exact file equivalence classes. Unmatched or skipped entries make the
// entire containing tree ineligible, including hidden files (except .DS_Store), packages and links.
private struct FolderIndex {
    struct Part: Hashable {
        let name: String
        let token: Int
    }
    var directories: [(folder: Item, count: Int)] = []

    // NSString's version returns a bridged string, which is slow to hash thousands of times.
    private static func parent(_ path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: 47) else { return "" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    func matches(_ files: [[Item]], progress: Progress) -> [[Item]] {
        var children = [String: [Part]](), sizes = [String: Int64]()
        func record(_ item: Item, token: Int) {
            let parent = Self.parent(item.path)
            children[parent, default: []].append(Part(name: item.name, token: token))
            sizes[parent, default: 0] &+= item.size
        }
        for (id, group) in files.enumerated() {
            if progress.isCancelled { return [] }
            for item in group { record(item, token: id) }
        }
        var classes = [[Part]: Int](), buckets = [Int: [Item]]()
        for (folder, count) in directories.sorted(by: { $0.folder.path.utf8.count > $1.folder.path.utf8.count }) {
            if progress.isCancelled { return [] }
            let parts = children.removeValue(forKey: folder.path) ?? []
            guard parts.count == count else { continue }
            let key = parts.sorted { $0.name < $1.name }
            let token = classes[key] ?? -(classes.count + 1)
            classes[key] = token
            let item = Item(path: folder.path, id: folder.id, size: sizes[folder.path] ?? 0, modified: folder.modified)
            record(item, token: token)
            if item.size > 0 { buckets[token, default: []].append(item) }
        }
        // Only show outer copies so a nested folder isn't counted twice.
        let duplicates = buckets.values.filter { $0.count > 1 }
        let parents = Set(duplicates.flatMap { $0.map(\.path) })
        return duplicates.map { group in
            group.filter { !parents.contains(Self.parent($0.path)) }
        }.filter { $0.count > 1 }
    }
}
