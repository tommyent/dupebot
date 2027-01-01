import Foundation

struct Relocation {
    let file: Item
    let destination: URL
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
    // The private preview carries exact volume identifiers. Other builds fail closed.
    static let approved = Set(Bundle.main.object(forInfoDictionaryKey: "DeletionVolumes") as? [String] ?? [])

    static func volume(_ file: Item) -> String? {
        var info = statfs()
        guard statfs(file.path, &info) == 0 else { return nil }
        if info.f_flags & UInt32(MNT_LOCAL) != 0 {
            return try? file.url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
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
        return lstat(item.path, &s) == 0 && item.matches(s) && s.st_nlink == 1
    }

    private static func verify(_ file: Item, _ keeper: Item, exact: Bool) throws {
        guard current(file), current(keeper) else { throw CocoaError(.fileReadUnknown) }
        if exact {
            let fork = getxattr(file.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW)
            guard fork == 0 || (fork < 0 && (errno == ENOATTR || errno == ENOTSUP)) else {
                throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey:
                    "Couldn’t rule out extra data in the resource fork. Both files were left in place."])
            }
            guard try ScannerEngine.identical(file, keeper) else { throw CocoaError(.fileReadUnknown) }
        }
        guard current(file), current(keeper) else { throw CocoaError(.fileReadUnknown) }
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
                  let id = volume(file), volumes.contains(id) else { throw error }
            throw TrashRefusal(file, keeper, error)
        }
        guard let trash else { throw CocoaError(.fileWriteUnknown) }
        return Relocation(file: file, destination: trash as URL)
    }

    static func deleteConfirmed(_ refusal: TrashRefusal, protected: [String],
                                volumes: Set<String> = approved) throws {
        let file = refusal.file, keeper = refusal.keeper
        guard let id = volume(file), volumes.contains(id),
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

    static func restore(_ move: Relocation) throws {
        var s = stat()
        guard lstat(move.destination.path, &s) == 0, move.file.matches(s) else { throw CocoaError(.fileReadUnknown) }
        try relocate(move.destination.path, move.file.path)
    }

    private static func relocate(_ from: String, _ to: String) throws {
        // Same-volume rename only. Never overwrite or fall back to copy-and-delete.
        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EXDEV {
                throw POSIXError(.EXDEV, userInfo: [NSLocalizedDescriptionKey: "Choose a folder on the same volume."])
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
