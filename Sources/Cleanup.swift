import Foundation

struct Relocation {
    let file: Item
    let destination: URL
}

enum Cleanup {
    static func current(_ item: Item) -> Bool {
        var s = stat()
        return lstat(item.path, &s) == 0 && item.matches(s) && s.st_nlink == 1
    }

    static func move(_ file: Item, keeping keeper: Item, exact: Bool, folder: URL?) throws -> Relocation {
        guard current(file), current(keeper) else { throw CocoaError(.fileReadUnknown) }
        if exact {
            let fork = getxattr(file.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW)
            guard fork == 0 || (fork < 0 && (errno == ENOATTR || errno == ENOTSUP)),
                  try ScannerEngine.identical(file, keeper) else { throw CocoaError(.fileReadUnknown) }
        } else if folder == nil { throw CocoaError(.fileWriteNoPermission) }
        guard current(file), current(keeper) else { throw CocoaError(.fileReadUnknown) }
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
        try FileManager.default.trashItem(at: file.url, resultingItemURL: &trash)
        guard let trash else { throw CocoaError(.fileWriteUnknown) }
        return Relocation(file: file, destination: trash as URL)
    }

    static func restore(_ move: Relocation) throws {
        var s = stat()
        guard lstat(move.destination.path, &s) == 0, move.file.matches(s) else { throw CocoaError(.fileReadUnknown) }
        try relocate(move.destination.path, move.file.path)
    }

    private static func relocate(_ from: String, _ to: String) throws {
        // Same-volume rename only. Never overwrite or fall back to copy-and-delete.
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // ExFAT and FAT have no exclusive rename. Claim the name first, so only our own empty file is replaced.
        let claim = open(to, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard claim >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        close(claim)
        guard rename(from, to) == 0 else {
            let code = errno
            unlink(to)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
