import Foundation

struct Relocation: Identifiable, Codable {
    let file: Item
    let destination: URL
    let volume: String?
    var date = Date()
    // Different cards can mount at the same path and reuse the same Trash names.
    var id: String { (volume ?? "") + "\0" + destination.path }

    init(file: Item, destination: URL) {
        self.file = file
        self.destination = destination
        volume = Cleanup.volume(destination.path)
    }

    private enum Key: String, CodingKey { case from, to, date, size, seconds, nanoseconds, device, inode, volume }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        file = Item(path: try box.decode(String.self, forKey: .from),
                    id: Identity(device: try box.decode(Int32.self, forKey: .device), inode: try box.decode(UInt64.self, forKey: .inode)),
                    size: try box.decode(Int64.self, forKey: .size),
                    modified: timespec(tv_sec: try box.decode(Int.self, forKey: .seconds), tv_nsec: try box.decode(Int.self, forKey: .nanoseconds)))
        destination = URL(fileURLWithPath: try box.decode(String.self, forKey: .to), isDirectory: false)
        date = try box.decode(Date.self, forKey: .date)
        volume = try box.decodeIfPresent(String.self, forKey: .volume)
    }
    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: Key.self)
        try box.encode(file.path, forKey: .from)
        try box.encode(destination.path, forKey: .to)
        try box.encode(date, forKey: .date)
        try box.encode(file.size, forKey: .size)
        try box.encode(file.modified.tv_sec, forKey: .seconds)
        try box.encode(file.modified.tv_nsec, forKey: .nanoseconds)
        try box.encode(file.id.device, forKey: .device)
        try box.encode(file.id.inode, forKey: .inode)
        try box.encodeIfPresent(volume, forKey: .volume)
    }
}

// Remembers moved files between launches. Each move adds a line as it happens, so quitting halfway loses nothing before it.
struct Journal {
    let url: URL

    static var standard: Journal? {
        guard let id = Bundle.main.bundleIdentifier,
              let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        else { return nil }
        return Journal(url: support.appendingPathComponent(id).appendingPathComponent("Moved files.jsonl"))
    }

    func load() -> [Relocation] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        return Self.latest(data.split(separator: 10).compactMap { try? decoder.decode(Relocation.self, from: $0) })
    }

    // Two moves can share a place in the Trash once it was emptied. Only the later file can still be there.
    static func latest(_ moves: [Relocation]) -> [Relocation] {
        var seen = Set<String>()
        return moves.reversed().filter { seen.insert($0.id).inserted }.reversed()
    }

    func append(_ move: Relocation) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // The line break comes first, so a line that was cut short doesn't spoil the next one.
        try FileHandle(fileDescriptor: fd, closeOnDealloc: true).write(contentsOf: Data([10]) + JSONEncoder().encode(move))
    }

    func replace(_ moves: [Relocation]) throws {
        let encoder = JSONEncoder()
        try moves.reduce(into: Data()) { $0 += Data([10]) + (try encoder.encode($1)) }.write(to: url, options: .atomic)
    }
}

struct TrashRefusal: Error, Identifiable {
    let file: Item
    let keeper: Item
    let reason: String
    var id: Identity { file.id }

    fileprivate init(_ file: Item, _ keeper: Item, _ error: Error) {
        self.file = file
        self.keeper = keeper
        reason = error.localizedDescription
    }
}

enum Cleanup {
    // Drives without a Trash where a file may be deleted for good, after a second confirmation. None unless this Mac lists
    // them: defaults write com.tommyent.dupebot DeletionVolumes -array <volume UUID or server/share>
    static let approved = Set(UserDefaults.standard.stringArray(forKey: "DeletionVolumes") ?? [])

    static func volume(_ path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        if info.f_flags & UInt32(MNT_LOCAL) != 0 {
            return try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        }
        let type = withUnsafeBytes(of: &info.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard type == "smbfs" else { return nil }
        let source = withUnsafeBytes(of: &info.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard source.hasPrefix("//") else { return nil }
        let parts = source.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let host = parts[0].split(separator: "@").last else { return nil }
        return String(host) + "/" + parts[1]
    }

    static func current(_ item: Item) -> Bool {
        var s = stat()
        return lstat(item.path, &s) == 0 && item.matches(s)
    }

    private static func unchanged(_ file: Item, _ keeper: Item) throws {
        guard current(file) else { throw failure(.ESTALE, "This file changed after the scan, or it is gone. Scan again to see it as it is now.") }
        guard current(keeper) else { throw failure(.ESTALE, "Left in place, because the copy to keep changed after the scan, or it is gone: " + keeper.path) }
    }

    private static func verify(_ file: Item, _ keeper: Item, exact: Bool) throws {
        try unchanged(file, keeper)
        // The kept copy may have a second name. It is still another file than the one that goes.
        var s = stat()
        guard lstat(file.path, &s) == 0, s.st_nlink == 1 else {
            throw failure(.EMLINK, "This file has a second name on the same disk (a hard link), so removing it would free no space. It was left in place.")
        }
        if exact {
            let fork = getxattr(file.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW)
            guard fork == 0 || (fork < 0 && (errno == ENOATTR || errno == ENOTSUP)) else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                    "Couldn’t rule out extra data in the resource fork. Both files were left in place."])
            }
            guard try ScannerEngine.identical(file, keeper) else {
                throw failure(.ESTALE, "Left in place, because it is no longer the same as the copy to keep: " + keeper.path)
            }
        }
        try unchanged(file, keeper)
    }

    static func move(_ file: Item, keeping keeper: Item, exact: Bool, folder: URL?,
                     volumes: Set<String> = approved,
                     trashItem: (URL, inout NSURL?) throws -> Void = {
                         try FileManager.default.trashItem(at: $0, resultingItemURL: &$1)
                     }) throws -> Relocation {
        guard exact || folder != nil else { throw CocoaError(.fileWriteNoPermission) }
        try verify(file, keeper, exact: exact)
        if let folder {
            guard folder.standardizedFileURL.path != file.url.deletingLastPathComponent().standardizedFileURL.path else { throw CocoaError(.fileWriteFileExists) }
            let name = file.name as NSString
            let suffix = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
            var target = folder.appendingPathComponent(file.name, isDirectory: false)
            var n = 2
            while true {
                do {
                    try relocate(file.path, target.path)
                    return Relocation(file: file, destination: target)
                } catch let error as POSIXError where error.code == .EEXIST {
                    target = folder.appendingPathComponent("\(name.deletingPathExtension) \(n)\(suffix)", isDirectory: false)
                    n += 1
                }
            }
        }
        var trash: NSURL?
        do {
            try trashItem(file.url, &trash)
        } catch CocoaError.userCancelled {
            throw CocoaError(.userCancelled)
        } catch POSIXError.ECANCELED {
            throw POSIXError(.ECANCELED)
        } catch {
            // A share mounted under two names shows one file as two copies with the same file number.
            guard trash == nil, current(file), current(keeper), file.id.inode != keeper.id.inode,
                  let id = volume(file.path), volumes.contains(id) else { throw error }
            throw TrashRefusal(file, keeper, error)
        }
        guard let trash else { throw CocoaError(.fileWriteUnknown) }
        return Relocation(file: file, destination: trash as URL)
    }

    static func deleteConfirmed(_ refusal: TrashRefusal, protected: [String],
                                volumes: Set<String> = approved) throws {
        let file = refusal.file, keeper = refusal.keeper
        guard let id = volume(file.path), volumes.contains(id),
              !protected.contains(where: { isPath(pathKey(file.path), within: pathKey($0)) })
        else { throw CocoaError(.fileWriteNoPermission) }
        let parent = open(file.url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(parent) }
        // The confirmation may have stayed open for minutes. Verify both copies again.
        try verify(file, keeper, exact: true)
        var s = stat()
        guard fstatat(parent, file.name, &s, AT_SYMLINK_NOFOLLOW) == 0, file.matches(s), s.st_nlink == 1,
              current(keeper) else { throw CocoaError(.fileReadUnknown) }
        guard unlinkat(parent, file.name, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // Puts a file back where it was. Returns true when that took a copy, and the moved file stays where it is as well.
    @discardableResult static func restore(_ move: Relocation) throws -> Bool {
        var s = stat()
        guard lstat(move.destination.path, &s) == 0 else {
            throw errno == ENOENT ? failure(.ENOENT, "This file is no longer where Dupebot moved it.") : failure()
        }
        if let drive = move.volume, volume(move.destination.path) != drive {
            throw failure(.ESTALE, "Connect the drive where Dupebot moved this file and try again.")
        }
        // Size and date, not the file number: a drive that was connected again can have other numbers.
        guard s.st_mode & S_IFMT == S_IFREG, s.st_size == move.file.size, s.st_mtimespec.tv_sec == move.file.modified.tv_sec,
              s.st_mtimespec.tv_nsec == move.file.modified.tv_nsec else {
            throw failure(.ESTALE, "This file changed after Dupebot moved it, so it was left alone.")
        }
        try FileManager.default.createDirectory(at: move.file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try relocate(move.destination.path, move.file.path)
            return false
        } catch let error as POSIXError where error.code == .ENOTSUP {
            try copy(move.destination.path, to: move.file.path)
            return true
        }
    }

    // True once a moved file can't come back: it is gone, and not just on a drive that isn't connected.
    static func gone(_ move: Relocation) -> Bool {
        var s = stat()
        guard lstat(move.destination.path, &s) != 0, errno == ENOENT else { return false }
        if let drive = move.volume {
            // Another card can have the same name. Ask the nearest folder that is there which drive it is on.
            var folder = move.destination.deletingLastPathComponent()
            while folder.path != "/", lstat(folder.path, &s) != 0 { folder.deleteLastPathComponent() }
            return volume(folder.path) == drive
        }
        let parts = move.destination.pathComponents
        return parts.count < 3 || parts[1] != "Volumes" || lstat("/Volumes/" + parts[2], &s) == 0
    }

    private static func failure(_ code: POSIXErrorCode? = nil, _ message: String? = nil) -> POSIXError {
        POSIXError(code ?? POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: message.map { [NSLocalizedDescriptionKey: $0] } ?? [:])
    }
    private static let taken = "Another file with this name is already there. Nothing was replaced."

    private static func relocate(_ from: String, _ to: String) throws {
        // Same-volume rename only. Never overwrite or fall back to copy-and-delete.
        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else {
            switch errno {
            case EXDEV: throw failure(.EXDEV, "Choose a folder on the same volume.")
            case EEXIST: throw failure(.EEXIST, taken)
            case ENOTSUP: throw failure(.ENOTSUP, "This drive can’t move a file without the risk of replacing another one, so it was left in place.")
            default: throw failure()
            }
        }
    }

    // ExFAT, FAT and some shares have no rename that refuses to overwrite. Write to a new file instead and compare it.
    // The only thing this ever removes is that new file, when it isn't a true copy.
    private static func copy(_ from: String, to: String) throws {
        let source = open(from, O_RDONLY | O_NOFOLLOW)
        guard source >= 0 else { throw failure() }
        defer { close(source) }
        let target = open(to, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard target >= 0 else { throw errno == EEXIST ? failure(.EEXIST, taken) : failure() }
        defer { close(target) }
        var s = stat(), mine = stat(), there = stat()
        do {
            guard fstat(source, &s) == 0, fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_DATA)) == 0, fsync(target) == 0,
                  fstat(target, &mine) == 0, mine.st_size == s.st_size else { throw failure() }
            guard try ScannerEngine.identical(source, target, size: s.st_size) else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            if fstat(target, &mine) == 0, lstat(to, &there) == 0, mine.st_ino == there.st_ino, mine.st_dev == there.st_dev { unlink(to) }
            throw error
        }
        // Dates and tags, as far as the drive keeps them.
        fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_METADATA))
    }
}
