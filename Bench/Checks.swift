import AppKit
import AVFAudio
import ImageIO

// DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftc -swift-version 5 -target arm64-apple-macosx13.0 -parse-as-library Sources/{Scanner,Media,Cleanup,Library,Review,Preview}.swift Bench/Checks.swift -o .build/checks && .build/checks
@main struct Checks {
    @MainActor static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("Sample")
        let destination = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: folder.deletingLastPathComponent(), resultingItemURL: nil) }
        let a = folder.appendingPathComponent("Fern.txt")
        let b = folder.appendingPathComponent("Fern copy.txt")
        let c = folder.appendingPathComponent("Sky.txt")
        for url in [a,b] { try Data("moss".utf8).write(to: url, options: .withoutOverwriting) }
        try Data("mist".utf8).write(to: c, options: .withoutOverwriting)
        let result = ScannerEngine().run(roots: [folder.path,folder.path], mode: .exact)
        precondition(result.errors.isEmpty && result.groups.count == 1 && result.groups[0].count == 2)
        let file = result.groups[0][0], keeper = result.groups[0][1]
        let moved = try Cleanup.move(file, keeping: keeper, exact: true, folder: destination)
        precondition(!Cleanup.current(file) && Cleanup.current(keeper))
        try Cleanup.restore(moved)
        precondition(Cleanup.current(file))
        try Data("other".utf8).write(to: moved.destination, options: .withoutOverwriting)
        // Copies often share a name: the second gets a free one, and what is there stays as it is.
        let renamed = try Cleanup.move(file, keeping: keeper, exact: true, folder: destination)
        precondition(renamed.destination != moved.destination && !Cleanup.current(file))
        let untouched = try String(contentsOf: moved.destination, encoding: .utf8)
        precondition(untouched == "other", "overwrote destination")
        try Cleanup.restore(renamed)
        precondition(Cleanup.current(file))
        do {
            _ = try Cleanup.move(file, keeping: keeper, exact: true, folder: folder)
            fatalError("moved a file within its own folder")
        } catch { precondition(Cleanup.current(file)) }
        try Data("changed".utf8).write(to: keeper.url)
        do {
            _ = try Cleanup.move(file, keeping: keeper, exact: true, folder: nil)
            fatalError("accepted a changed keeper")
        } catch { precondition(Cleanup.current(file)) }
        let unavailable = ScannerEngine().run(roots: [folder.appendingPathComponent("missing").path], mode: .exact)
        precondition(!unavailable.errors.isEmpty)
        // A year in brackets tells two films apart. A copy number doesn't.
        precondition(ScannerEngine.normalized("Dune (1984).mkv") != ScannerEngine.normalized("Dune (2021).mkv"), "dropped the year")
        precondition(ScannerEngine.normalized("Dune (12).mkv") == ScannerEngine.normalized("dune copy 2.mkv"))
        try hidden(folder.appendingPathComponent("Hidden"))
        try packages(folder.appendingPathComponent("Packages"))
        try external(folder.appendingPathComponent("External"))
        try batch(folder.appendingPathComponent("Batch"))
        try fallback(folder.appendingPathComponent("Fallback"))
        try memory(folder.appendingPathComponent("Memory"))
        try aliases(folder.appendingPathComponent("Aliases"))
        try browsing(folder.appendingPathComponent("Pages"))
        try orphaned(folder.appendingPathComponent("Orphaned"))
        try visited(folder.appendingPathComponent("Visited"))
        try late(folder.appendingPathComponent("Late"))
        try markup(folder.appendingPathComponent("Markup"))
        try vector(folder.appendingPathComponent("Vector"))
        try opened(folder.appendingPathComponent("Opened"))
        arrows()
        try mixed(folder.appendingPathComponent("Mixed"))
        try ties(folder.appendingPathComponent("Ties"))
        try marks(folder.appendingPathComponent("Marks"))
        try twice(folder.appendingPathComponent("Twice"))
        try relaunched(folder.appendingPathComponent("Relaunched"))
        try torn(folder.appendingPathComponent("Torn"))
        for kind in ["ExFAT", "MS-DOS FAT32"] { try camera(folder.appendingPathComponent("Camera \(kind)"), kind) }
        try counted(folder.appendingPathComponent("Counted"))
        try pictures(folder.appendingPathComponent("Pictures"))
        try tracks(folder.appendingPathComponent("Tracks"))
        print("Move, restore, collision, changed keeper, overlapping roots and missing folder passed")
    }

    static func put(_ url: URL, _ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
    }

    static func hidden(_ folder: URL) throws {
        // Finder hides ~/Library with a flag, not a leading dot.
        var library = folder.appendingPathComponent("Library")
        try put(folder.appendingPathComponent("Fern.txt"), "moss")
        try put(library.appendingPathComponent("Fern.txt"), "moss")
        var values = URLResourceValues()
        values.isHidden = true
        try library.setResourceValues(values)
        precondition(ScannerEngine().run(roots: [folder.path], mode: .exact).groups.isEmpty, "scanned a hidden folder")
        precondition(ScannerEngine().run(roots: [library.path], mode: .exact).count == 1, "skipped a hidden folder chosen as root")
    }

    static func packages(_ folder: URL) throws {
        // Part of a document, plug-in or catalog is not a spare copy, also when its own app isn't installed.
        for name in ["Song.band", "Reverb.component", "Synth.vst3", "Photos.lrdata", "Build.xcarchive", "Script.scptd"] {
            let inside = folder.appendingPathComponent(name).appendingPathComponent("Contents/part.bin")
            try put(inside, "moss")
            precondition(ScannerEngine().run(roots: [folder.path], mode: .exact).count == 0, "looked inside \(name)")
        }
        for name in ["three.js", "Site v1.2", "example.com"] {
            try put(folder.appendingPathComponent(name).appendingPathComponent("plain.txt"), "moss")
        }
        precondition(ScannerEngine().run(roots: [folder.path], mode: .exact).count == 3, "skipped an ordinary folder with a dot")
    }

    static func hdiutil(_ arguments: [String]) throws {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        tool.arguments = arguments + ["-quiet"]
        try tool.run()
        tool.waitUntilExit()
        precondition(tool.terminationStatus == 0, "hdiutil \(arguments)")
    }

    static func external(_ folder: URL) throws {
        // ExFAT has no exclusive rename, so a move is refused and both copies stay. Uses a small disk image of its own.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("disk.dmg").path, disk = folder.appendingPathComponent("disk")
        try hdiutil(["create", "-size", "20m", "-fs", "ExFAT", "-volname", "DUPECHECK", image])
        try hdiutil(["attach", "-nobrowse", "-mountpoint", disk.path, image])
        defer { try? hdiutil(["detach", disk.path]) }
        let review = disk.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        try put(disk.appendingPathComponent("A/Fern.txt"), "moss")
        try put(disk.appendingPathComponent("B/Fern.txt"), "moss")
        let pair = ScannerEngine().run(roots: [disk.path], mode: .exact).groups[0]
        do {
            _ = try Cleanup.move(pair[1], keeping: pair[0], exact: true, folder: review)
            fatalError("moved without an exclusive rename")
        } catch let error as POSIXError { precondition(error.code == .ENOTSUP) }
        precondition(pair.allSatisfy(Cleanup.current))
        for name in ["A", "B"] { try put(folder.appendingPathComponent("Here/\(name)"), "moss") }
        let here = ScannerEngine().run(roots: [folder.appendingPathComponent("Here").path], mode: .exact).groups[0]
        do {
            _ = try Cleanup.move(here[1], keeping: here[0], exact: true, folder: review)
            fatalError("moved to another volume")
        } catch { precondition(error.localizedDescription.contains("same volume"), error.localizedDescription) }
        precondition(here.allSatisfy(Cleanup.current))
        let left = try FileManager.default.contentsOfDirectory(atPath: review.path)
        precondition(left.isEmpty, "left something behind")
    }

    @MainActor static func batch(_ folder: URL) throws {
        // A copy with a hard link elsewhere is refused. The rest of the selection still moves.
        let source = folder.appendingPathComponent("Source"), review = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        for name in ["Large 1", "Large 2"] { try put(source.appendingPathComponent(name), String(repeating: "moss", count: 99)) }
        for name in ["Large 1", "Large 2"] {
            try FileManager.default.linkItem(at: source.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        for i in 0..<3 { for j in 0..<2 { try put(source.appendingPathComponent("Small \(i) \(j)"), "mist \(i)") } }
        let library = Library()
        func wait() { while library.busy { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        library.add([source]); library.scan(); wait()
        library.select(library.groups, newest: false)
        precondition(library.groups.count == 4 && library.selected.count == 4)
        library.cleanup(to: review); wait()
        precondition(library.moves.count == 3 && library.errors.count == 1, "one refused file stopped the rest")
        precondition(library.errors.first?.file == source.appendingPathComponent("Large 2"))
        library.restore(); wait()
        precondition(library.moves.isEmpty && library.errors.isEmpty)
    }

    static func fallback(_ folder: URL) throws {
        for name in ["Quartz", "Flint"] { try put(folder.appendingPathComponent(name), "stone") }
        let pair = ScannerEngine().run(roots: [folder.path], mode: .exact).groups[0]
        let file = pair[0], keeper = pair[1], allowed: Set = [Cleanup.volume(file)!]
        func refused(_ volumes: Set<String>, _ error: CocoaError.Code, exact: Bool = true) -> TrashRefusal? {
            do {
                _ = try Cleanup.move(file, keeping: keeper, exact: exact, folder: nil, volumes: volumes) {
                    _, _ in throw CocoaError(error)
                }
                fatalError("Unexpected move")
            } catch let refusal as TrashRefusal { return refusal }
            catch { return nil }
        }
        precondition(refused([], .fileWriteNoPermission) == nil)
        precondition(refused(allowed, .fileWriteNoPermission, exact: false) == nil)
        precondition(refused(allowed, .userCancelled) == nil, "Offered deletion after cancellation")
        let fork = "com.apple.ResourceFork"
        var original = [file.modified, file.modified]
        precondition(setxattr(file.path, fork, "stone", 5, 0, XATTR_CREATE) == 0)
        precondition(utimensat(AT_FDCWD, file.path, &original, 0) == 0 && Cleanup.current(file))
        precondition(refused(allowed, .fileWriteNoPermission) == nil)
        precondition(removexattr(file.path, fork, 0) == 0)
        precondition(utimensat(AT_FDCWD, file.path, &original, 0) == 0 && Cleanup.current(file))
        let review = refused(allowed, .fileWriteNoPermission)!
        precondition(pair.allSatisfy(Cleanup.current))
        func blocked(_ volumes: Set<String>, _ protected: [String] = []) {
            do {
                try Cleanup.deleteConfirmed(review, protected: protected, volumes: volumes)
                fatalError("Deleted a protected or changed item")
            } catch { precondition(Cleanup.current(file)) }
        }
        blocked([])
        blocked(allowed, [folder.path])
        let writer = try FileHandle(forWritingTo: keeper.url)
        try writer.write(contentsOf: Data("water".utf8))
        try writer.close()
        var times = [keeper.modified, keeper.modified]
        precondition(utimensat(AT_FDCWD, keeper.path, &times, 0) == 0 && Cleanup.current(keeper))
        blocked(allowed)
        try FileManager.default.moveItem(at: keeper.url, to: folder.appendingPathComponent("Moved"))
        blocked(allowed)
        print("Trash cancellation, volume, mode, protection, missing and same-stat changed keeper passed")
    }

    @MainActor static func browsing(_ folder: URL) throws {
        let source = folder.appendingPathComponent("Source")
        let review = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        for name in ["Brass", "Slate", "Stone"] {
            let root = source.appendingPathComponent(name)
            try put(root.appendingPathComponent("Notes/Draft.swift"), "struct Prism {}\n")
            try put(root.appendingPathComponent("Nodes.csv"), "name,n\n\"First, last\",7\n")
            try put(root.appendingPathComponent("Broken.zip"), "PK\u{05}\u{06}malformed")
        }
        try put(source.appendingPathComponent("Stone/.secret"), "different")
        let library = Library()
        func wait() { while library.busy { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        library.add([source])
        library.scan(); wait()
        let exact = library.page.visible
        precondition(exact.count == 3 && library.page.totals[.folder]?.count == 1)
        library.setFilter(\.kind, .folder)
        precondition(!library.canMove && Set(library.page.visible[0].items.map(\.name)) == ["Brass", "Slate"])
        library.setFilter(\.kind, .all)
        let row = exact[1], choose = row.items[1]
        library.page.active = row.id
        library.page.positions[row.id] = choose.id
        library.keep(choose, in: row)
        library.mode = .name
        precondition(library.page.visible.isEmpty && library.selected.isEmpty)
        library.scan(); wait()
        precondition(library.page.visible.count == 3)
        library.mode = .exact
        precondition(library.page.active == row.id && library.page.positions[row.id] == choose.id && library.selected.count == 2)
        library.cleanup(to: review); wait()
        precondition(library.moves.count == 2 && library.errors.isEmpty)
        precondition(library.page.visible.count == 2 && library.page.active == exact[2].id)
        precondition(library.page.totals[.folder] == nil && Cleanup.current(choose))
        library.mode = .name
        precondition(library.page.visible.count == 2)
        library.restore(); wait()
        precondition(library.page.visible.count == 3 && library.moves.isEmpty)
        library.mode = .exact
        precondition(library.page.visible.count == 3 && library.page.totals[.folder]?.count == 1)
        library.setFilter(\.ext, "CSV")
        guard case let .table(rows) = PreviewContent.read(library.page.visible[0].items[0]) else { fatalError() }
        precondition(rows == [["name","n"],["First, last","7"]])
        library.mode = .images
        library.mode = .exact
        precondition(library.page.ext == "CSV" && library.page.visible.count == 1)
        library.setFilter(\.ext, "swift")
        guard case .text("struct Prism {}\n", false) = PreviewContent.read(library.page.visible[0].items[0]) else { fatalError() }
        library.setFilter(\.ext, "zip")
        guard case .icon = PreviewContent.read(library.page.visible[0].items[0]) else { fatalError() }
        print("Mode cache, folder contents, filters, next set, undo across modes and previews passed")
    }

    @MainActor static func settle(_ library: Library) {
        while library.busy { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    @MainActor static func orphaned(_ folder: URL) throws {
        // Another mode can move the copy a saved selection meant to keep. What is left of that set must not all stay selected.
        let source = folder.appendingPathComponent("Source"), review = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        for name in ["A", "B", "C"] { for file in ["Fern.txt", "Moss.txt"] { try put(source.appendingPathComponent("\(name)/\(file)"), file) } }
        let library = Library()
        library.add([source]); library.scan(); settle(library)
        library.select(library.page.visible, newest: false)
        let row = library.page.visible[0], keeper = row.items[0]
        library.mode = .name
        library.scan(); settle(library)
        library.selected = [keeper.id]
        library.cleanup(to: review); settle(library)
        library.mode = .exact
        let left = library.page.visible.first { $0.id == row.id }!
        precondition(left.items.count == 2 && left.items.contains { !library.selected.contains($0.id) }, "selected every copy left")
        precondition(library.selected.count == 2, "dropped the choices in another set")
        library.cleanup(to: review); settle(library)
        precondition(library.moves.count == 3 && library.errors.isEmpty, "one set blocked the whole cleanup")
    }

    @MainActor static func visited(_ folder: URL) throws {
        // A mode that was opened but never scanned has no results to update.
        let source = folder.appendingPathComponent("Source"), review = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        for name in ["A", "B"] { try put(source.appendingPathComponent(name), "moss") }
        let library = Library()
        library.add([source])
        library.mode = .name
        library.mode = .exact
        library.scan(); settle(library)
        library.select(library.page.visible, newest: false)
        library.cleanup(to: review); settle(library)
        precondition(library.moves.count == 1 && !library.hasScan(.name), "marked an unscanned mode as scanned")
    }

    @MainActor static func late(_ folder: URL) throws {
        // A scan made after a move never saw the moved files, so restoring them can't bring their sets back.
        let source = folder.appendingPathComponent("Source"), review = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        for name in ["A/Fern.txt", "B/Fern.txt"] { try put(source.appendingPathComponent(name), "moss") }
        let library = Library()
        library.add([source]); library.scan(); settle(library)
        library.select(library.page.visible, newest: false)
        library.cleanup(to: review); settle(library)
        library.mode = .name
        library.scan(); settle(library)
        library.mode = .exact
        library.scan(); settle(library)
        library.restore(); settle(library)
        precondition(library.moves.isEmpty && library.groups.isEmpty)
        precondition(library.status.contains("Scan again"), "said the results were current: \(library.status)")
        library.mode = .name
        precondition(library.status.contains("Scan again"), "said the saved results were current: \(library.status)")
    }

    static func mixed(_ folder: URL) throws {
        // Twelve large files alike where the scanner samples them, but of three kinds. Many at once take the hashing path.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<12 {
            var data = Data(count: 1 << 20)
            data[200_000] = UInt8(i % 3)
            try data.write(to: folder.appendingPathComponent("\(i).bin"))
        }
        let groups = ScannerEngine().run(roots: [folder.path], mode: .exact).groups
        let kinds = groups.map { Set($0.map { Int($0.name.dropLast(4))! % 3 }) }
        precondition(groups.count == 3 && groups.allSatisfy { $0.count == 4 } && kinds.allSatisfy { $0.count == 1 }, "mixed up different files")
    }

    @MainActor static func ties(_ folder: URL) throws {
        // Finder gives a copy its original's date. Keeping the newest must not mean keeping "Fern copy" over "Fern".
        for name in ["Fern.txt", "Fern copy.txt"] { try put(folder.appendingPathComponent(name), "moss") }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for name in ["Fern.txt", "Fern copy.txt"] {
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.appendingPathComponent(name).path)
        }
        let library = Library()
        library.add([folder]); library.scan(); settle(library)
        for newest in [true, false] {
            library.select(library.page.visible, newest: newest)
            let names = library.groups[0].items.filter { library.selected.contains($0.id) }.map(\.name)
            precondition(names == ["Fern copy.txt"], "marked \(names) with newest \(newest)")
        }
    }

    @MainActor static func marks(_ folder: URL) throws {
        // Marks outlive a filter, but only sets on screen are moved.
        let source = folder.appendingPathComponent("Source"), review = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        for name in ["A", "B"] { for file in ["Fern.txt", "Moss.csv"] { try put(source.appendingPathComponent("\(name)/\(file)"), file) } }
        let library = Library()
        library.add([source]); library.scan(); settle(library)
        library.select(library.page.visible, newest: false)
        library.setFilter(\.ext, "csv")
        precondition(library.selected.count == 2, "a filter dropped the marks it hid")
        library.cleanup(to: review); settle(library)
        precondition(library.moves.map(\.file.name) == ["Moss.csv"], "moved a file that was not on screen")
        // That emptied the filtered list, but not the scan. One step shows what is left, and it can still be moved.
        library.setFilter(\.kind, .document)
        precondition(library.page.visible.isEmpty && library.status.hasSuffix("1 set left"), library.status)
        library.showAll()
        precondition(library.selected.count == 1 && library.page.visible.count == 1 && library.page.kind == .all, "lost the other set's mark")
        library.cleanup(to: review); settle(library)
        precondition(library.moves.count == 2 && library.selected.isEmpty && library.errors.isEmpty)
    }

    static func files(_ folder: URL) -> [Item] {
        try! FileManager.default.contentsOfDirectory(atPath: folder.path).map { name in
            var s = stat()
            let path = folder.appendingPathComponent(name).path
            precondition(lstat(path, &s) == 0)
            return Item(path: path, id: Identity(device: s.st_dev, inode: s.st_ino), size: s.st_size, modified: s.st_mtimespec)
        }
    }

    static func markup(_ folder: URL) throws {
        // Both can be plain bytes, but their markup is not a preview. Quick Look draws them.
        try put(folder.appendingPathComponent("Fern.rtf"), #"{\rtf1\ansi Moss}"#)
        try put(folder.appendingPathComponent("Fern.pdf"), "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n")
        for file in files(folder) {
            guard case .icon = PreviewContent.read(file) else { fatalError("showed the markup of \(file.name)") }
        }
    }

    @MainActor static func vector(_ folder: URL) throws {
        // Image I/O has no SVG decoder.
        try put(folder.appendingPathComponent("Fern.svg"), #"<svg xmlns="http://www.w3.org/2000/svg" width="90" height="90"><rect width="90" height="90"/></svg>"#)
        let file = files(folder)[0]
        var image: CGImage?, done = false
        Task { image = await ImageReader().load(file, side: 150); done = true }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(image != nil, "no preview for an SVG")
    }

    static func opened(_ folder: URL) throws {
        // Finder leaves .DS_Store in folders it has shown. Any other hidden file still counts as a difference.
        for name in ["A", "B"] { try put(folder.appendingPathComponent("\(name)/Fern.txt"), "moss") }
        func folders() -> Int { ScannerEngine().run(roots: [folder.path], mode: .exact, options: Options(includeContainers: true)).folders.count }
        try put(folder.appendingPathComponent("A/.DS_Store"), "view")
        precondition(folders() == 1, "missed a copy of a folder opened in Finder")
        try put(folder.appendingPathComponent("A/.secret"), "moss")
        precondition(folders() == 0, "ignored a hidden file")
    }

    static func twice(_ folder: URL) throws {
        // One share mounted under two names shows each file as a copy of itself, with the same file number on two devices.
        // Two attached copies of one disk image look the same. Permanent deletion must not be offered.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let disks = ["one", "two"].map { folder.appendingPathComponent($0) }
        let images = disks.map { $0.appendingPathExtension("dmg") }
        try hdiutil(["create", "-size", "5m", "-fs", "HFS+", "-volname", "DUPETWICE", images[0].path])
        try hdiutil(["attach", "-nobrowse", "-mountpoint", disks[0].path, images[0].path])
        do {
            defer { try? hdiutil(["detach", disks[0].path]) }
            try put(disks[0].appendingPathComponent("Fern.txt"), "moss")
        }
        try FileManager.default.copyItem(at: images[0], to: images[1])
        defer { for disk in disks { try? hdiutil(["detach", disk.path]) } }
        for (disk, image) in zip(disks, images) { try hdiutil(["attach", "-nobrowse", "-mountpoint", disk.path, image.path]) }
        let pair = ScannerEngine().run(roots: disks.map(\.path), mode: .exact).groups[0]
        precondition(pair.count == 2 && pair[0].id.inode == pair[1].id.inode && pair[0].id.device != pair[1].id.device)
        var offered = false
        do {
            _ = try Cleanup.move(pair[0], keeping: pair[1], exact: true, folder: nil, volumes: [Cleanup.volume(pair[0])!]) {
                _, _ in throw CocoaError(.featureUnsupported)
            }
        } catch is TrashRefusal { offered = true } catch {}
        if offered { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Offered to delete a file that may be its own kept copy"]) }
    }

    @MainActor static func arrows() {
        // Left and right change the file, except while typing, in a sheet or with a modifier held.
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags.union([.function, .numericPad]),
                timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
        }
        func offset(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ responder: NSResponder? = nil, sheet: Bool = false) -> Int? {
            ArrowKeys.offset(key(code, flags), responder: responder, sheet: sheet)
        }
        // In the Quick Look window up and down change the set. Everything else there stays Quick Look's own.
        precondition(ArrowKeys.sets(key(125), responder: nil) == 1 && ArrowKeys.sets(key(126), responder: nil) == -1)
        precondition([49, 123, 124].allSatisfy { ArrowKeys.sets(key($0), responder: nil) == nil }, "took a key from Quick Look")
        precondition(ArrowKeys.sets(key(125), responder: NSTextView()) == nil && ArrowKeys.sets(key(125, .shift), responder: nil) == nil)
        precondition(offset(49) == 0 && offset(49, [], NSTextView()) == nil)
        precondition(offset(123) == -1 && offset(124) == 1 && offset(124, [], NSView()) == 1 && offset(124, .capsLock) == 1)
        precondition(offset(125) == nil && offset(126) == nil, "took the list's own arrows")
        precondition(offset(124, [], NSTextView()) == nil, "took an arrow from a text field")
        precondition(offset(124, [], sheet: true) == nil, "took an arrow from a sheet")
        for flag in [NSEvent.ModifierFlags.command, .option, .control, .shift] { precondition(offset(124, flag) == nil) }
    }

    static func memory(_ folder: URL) throws {
        // More than eight alike are hashed first, which must not keep their contents in memory.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 0..<10 { try Data(count: 32 << 20).write(to: folder.appendingPathComponent("\(i).bin")) }
        var start = rusage(), end = rusage()
        getrusage(RUSAGE_SELF, &start)
        precondition(ScannerEngine().run(roots: [folder.path], mode: .exact).groups.first?.count == 10)
        getrusage(RUSAGE_SELF, &end)
        precondition(end.ru_maxrss - start.ru_maxrss < 100 << 20, "kept \((end.ru_maxrss - start.ru_maxrss) >> 20) MB")
    }

    @MainActor static func aliases(_ folder: URL) throws {
        // The same folder by its /private name, or written in another case, is still protected and still ignored.
        let keep = folder.appendingPathComponent("Keep")
        for name in ["a", "b"] { try put(keep.appendingPathComponent(name), "moss") }
        try put(folder.appendingPathComponent("Keepsake/c"), "moss")
        let path = keep.standardizedFileURL.path
        precondition(path.hasPrefix("/var/"))
        let library = Library(), saved = library.protected
        defer { library.protected = saved }
        let groups = ScannerEngine().run(roots: [folder.path], mode: .exact).groups.map(Cluster.init)
        for alias in [path, "/private" + path, path.uppercased()] {
            library.protected = [alias]
            library.select(groups, newest: true)
            let names = groups[0].items.filter { library.selected.contains($0.id) }.map(\.name)
            precondition(names == ["c"], "selected \(names) with \(alias) protected")
            for ignored in [alias, alias + "/a"] {
                let count = ScannerEngine().run(roots: [folder.path], mode: .exact, options: Options(ignored: [ignored])).count
                precondition(count == (ignored == alias ? 1 : 2), "scanned \(ignored)")
            }
        }
    }

    @MainActor static func relaunched(_ folder: URL) throws {
        // Two cleanups, then a new Library as after a quit. One cleanup comes back alone, into a folder that is gone by then.
        let source = folder.appendingPathComponent("Source"), review = folder.appendingPathComponent("Review")
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        for name in ["A", "B"] { for file in ["Fern.txt", "Moss.csv"] { try put(source.appendingPathComponent("\(name)/\(file)"), file) } }
        let journal = Journal(url: folder.appendingPathComponent("State/Moved.jsonl"))
        var library = Library(journal: journal)
        library.add([source]); library.scan(); settle(library)
        for ext in ["csv", "txt"] {
            library.setFilter(\.ext, ext)
            library.select(library.page.visible, newest: false)
            library.cleanup(to: review); settle(library)
        }
        precondition(library.moves.count == 2 && library.errors.isEmpty)
        let sent = library.moves
        for move in sent { try? FileManager.default.removeItem(at: move.file.url.deletingLastPathComponent()) }
        library = Library(journal: journal)
        precondition(library.moves.map(\.id) == sent.map(\.id) && Set(library.moves.map(\.date)).count == 2, "forgot moved files after a quit")
        library.restore([library.moves[1]]); settle(library)
        precondition(library.moves.map(\.id) == [sent[0].id] && library.errors.isEmpty && !library.hasScan(.exact))
        let text = try String(contentsOf: sent[1].file.url, encoding: .utf8)
        precondition(text == "Fern.txt" && library.status == "1 restored", library.status)
        // Once the Trash is emptied a file can't come back, and isn't offered again.
        try FileManager.default.removeItem(at: sent[0].destination)
        library = Library(journal: journal)
        for _ in 0..<100 where !library.moves.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(library.moves.isEmpty && journal.load().isEmpty, "offered a file that is gone")
        // A drive that isn't connected is not the same as gone.
        let away = Relocation(file: sent[0].file, destination: URL(fileURLWithPath: "/Volumes/Dupebot \(UUID())/Fern.txt"))
        precondition(!Cleanup.gone(away), "forgot a file on a drive that isn't connected")
    }

    static func torn(_ folder: URL) throws {
        // A line cut short by a crash costs that move only. A later file in the same place replaces the earlier one.
        try put(folder.appendingPathComponent("Fern.txt"), "moss")
        let journal = Journal(url: folder.appendingPathComponent("Moved.jsonl")), file = files(folder)[0]
        func move(_ name: String) -> Relocation { Relocation(file: file, destination: folder.appendingPathComponent(name)) }
        try journal.append(move("One"))
        let handle = try FileHandle(forWritingTo: journal.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"from\":\"/Fe".utf8))
        try journal.append(move("Two"))
        try journal.append(move("One"))
        precondition(journal.load().map(\.destination.lastPathComponent) == ["Two", "One"])
        precondition(journal.load()[1].file.modified.tv_nsec == file.modified.tv_nsec, "lost part of the date")
    }

    @MainActor static func camera(_ folder: URL, _ kind: String) throws {
        // Trash works on these drives, but nothing there renames without the risk of replacing a file. Restore copies.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("disk.dmg").path, disk = folder.appendingPathComponent("disk")
        try hdiutil(["create", "-size", "40m", "-fs", kind, "-volname", "DUPECAMERA", image])
        try hdiutil(["attach", "-nobrowse", "-mountpoint", disk.path, image])
        var attached = true
        defer { if attached { try? hdiutil(["detach", disk.path]) } }
        for name in ["A", "B"] { try put(disk.appendingPathComponent("\(name)/Fern.txt"), String(repeating: "moss", count: 400_000)) }
        let pair = ScannerEngine().run(roots: [disk.path], mode: .exact).groups[0]
        let moved = try Cleanup.move(pair[1], keeping: pair[0], exact: true, folder: nil)
        precondition(!FileManager.default.fileExists(atPath: pair[1].path))
        // Connected again, the drive has other device and file numbers.
        try hdiutil(["detach", disk.path]); attached = false
        try hdiutil(["attach", "-nobrowse", "-mountpoint", disk.path, image]); attached = true
        try put(pair[1].url, "someone else's")
        do { try Cleanup.restore(moved); fatalError("replaced a file on \(kind)") }
        catch let error as POSIXError { precondition(error.code == .EEXIST, "\(error)") }
        let other = try String(contentsOf: pair[1].url, encoding: .utf8)
        precondition(other == "someone else's" && FileManager.default.fileExists(atPath: moved.destination.path))
        try FileManager.default.removeItem(at: pair[1].url)
        let copied = try Cleanup.restore(moved)
        precondition(copied && FileManager.default.contentsEqual(atPath: pair[0].path, andPath: pair[1].path), "no true copy on \(kind)")
        precondition(FileManager.default.contentsEqual(atPath: moved.destination.path, andPath: pair[1].path), "the moved file didn't stay on \(kind)")
        var s = stat()
        precondition(lstat(pair[1].path, &s) == 0 && s.st_mtimespec.tv_sec == pair[1].modified.tv_sec, "lost the date on \(kind)")
        // Restoring by copy makes a new file, so open and saved scans must not put the old entry back on screen.
        try put(disk.appendingPathComponent("C/Fern.txt"), String(repeating: "moss", count: 400_000))
        let library = Library()
        library.add([disk])
        library.mode = .name; library.scan(); settle(library)
        library.mode = .exact; library.scan(); settle(library)
        precondition(library.groups.count == 1 && library.groups[0].items.count == 3)
        library.selected = [library.groups[0].items[2].id]
        library.cleanup(to: nil); settle(library)
        precondition(library.moves.count == 1 && library.groups[0].items.count == 2)
        library.restore([library.moves[0]]); settle(library)
        precondition(library.groups.count == 1 && library.groups[0].items.count == 2 && library.groups[0].items.allSatisfy(Cleanup.current),
                     "put a copied file's old entry back on \(kind)")
        precondition(library.status.contains("Scan again"), library.status)
        library.mode = .name
        precondition(library.groups.count == 1 && library.groups[0].items.count == 2 && library.status.contains("Scan again"), library.status)
    }

    static func counted(_ folder: URL) throws {
        // The bar ends full: two alike, two that differ late, and ten alike, which are hashed instead.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func make(_ name: String, _ size: Int, _ mark: UInt8 = 0) throws {
            var data = Data(count: size)
            data[size - 100] = mark
            try data.write(to: folder.appendingPathComponent(name))
        }
        for i in 0..<2 { try make("same \(i)", 3 << 20); try make("late \(i)", 2 << 20, UInt8(i)) }
        for i in 0..<10 { try make("many \(i)", 1 << 20) }
        let progress = Progress(totalUnitCount: -1)
        precondition(ScannerEngine(progress: progress).run(roots: [folder.path], mode: .exact).groups.count == 2)
        precondition(progress.totalUnitCount == 15 << 20 && progress.completedUnitCount == progress.totalUnitCount,
                     "ended at \(progress.completedUnitCount) of \(progress.totalUnitCount)")
    }

    static func sets(_ folder: URL, _ mode: Mode) -> Set<Set<String>> {
        let report = ScannerEngine().run(roots: [folder.path], mode: mode)
        precondition(report.errors.isEmpty, "\(report.errors)")
        return Set(report.groups.map { Set($0.map(\.name)) })
    }

    static func pictures(_ folder: URL) throws {
        // Pages that are mostly white, one design in two colors, and two lights in the dark are different pictures.
        // A small, rough JPEG of one is not, nor is one with 4% cut off in a corner.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func draw(_ name: String, _ side: Int, paper: CGColor, ink: CGColor, seed: Int, cut: Double = 0, light: CGPoint? = nil) throws {
            let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.scaleBy(x: Double(side) / (100 - cut), y: Double(side) / (100 - cut))
            context.translateBy(x: -cut, y: 0)
            context.setFillColor(paper)
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
            context.setFillColor(ink)
            if let light { context.fillEllipse(in: CGRect(x: light.x, y: light.y, width: 12, height: 12)) }
            else { for line in 0..<14 { context.fill(CGRect(x: 8, y: 7 * line + 2, width: (line * line * seed + 31 * seed) % 80, height: 3)) } }
            let type = name.hasSuffix("png") ? "public.png" : "public.jpeg"
            let file = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, type as CFString, 1, nil)!
            CGImageDestinationAddImage(file, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.3] as CFDictionary)
            precondition(CGImageDestinationFinalize(file))
        }
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1), black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        let red = CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1), blue = CGColor(red: 0.2, green: 0.2, blue: 0.8, alpha: 1)
        for seed in 1...4 { try draw("page \(seed).png", 800, paper: white, ink: black, seed: seed) }
        try draw("page 1 small.jpg", 240, paper: white, ink: black, seed: 1)
        try draw("red.png", 800, paper: red, ink: white, seed: 9)
        try draw("blue.png", 800, paper: blue, ink: white, seed: 9)
        for name in ["blank 1.png", "blank 2.png"] { try draw(name, 300, paper: white, ink: white, seed: 1) }
        try draw("page 2 cut.png", 760, paper: white, ink: black, seed: 2, cut: 4)
        try draw("light 1.png", 400, paper: black, ink: white, seed: 0, light: CGPoint(x: 40, y: 50))
        try draw("light 2.png", 400, paper: black, ink: white, seed: 0, light: CGPoint(x: 44, y: 47))
        let found = sets(folder, .images)
        precondition(found == [["page 1.png", "page 1 small.jpg"], ["page 2.png", "page 2 cut.png"]], "\(found)")
    }

    static func tracks(_ folder: URL) throws {
        // Melodies of one length and volume are different recordings. Half the volume at another sample rate is not.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func play(_ name: String, rate: Double, volume: Float, seed: Int) throws {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let file = try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate * 20))!
            buffer.frameLength = buffer.frameCapacity
            for i in 0..<Int(buffer.frameLength) {
                let time = Double(i) / rate, step = Int(time * 2)
                buffer.floatChannelData![0][i] = volume * Float(sin(2 * .pi * 220 * pow(2, Double((step * step * seed + 5 * seed) % 13) / 12) * time))
            }
            try file.write(from: buffer)
        }
        for seed in 1...4 { try play("tune \(seed).wav", rate: 44100, volume: 0.5, seed: seed) }
        try play("tune 1 thin.wav", rate: 22050, volume: 0.25, seed: 1)
        let found = sets(folder, .audio)
        precondition(found == [["tune 1.wav", "tune 1 thin.wav"]], "\(found)")
        // A header can claim a sample rate that is not a number. That file is reported, and the scan goes on.
        func big(_ value: some FixedWidthInteger) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        var caf = Data("caff".utf8) + big(UInt16(1)) + big(UInt16(0)) + Data("desc".utf8) + big(Int64(32))
        caf += big(Double.nan.bitPattern) + Data("lpcm".utf8) + [0, 2, 1, 1, 16].reduce(Data()) { $0 + big(UInt32($1)) }
        caf += Data("data".utf8) + big(Int64(200_004)) + Data(count: 200_004)
        try caf.write(to: folder.appendingPathComponent("damaged.caf"))
        let report = ScannerEngine().run(roots: [folder.path], mode: .audio)
        precondition(report.groups.count == 1 && report.errors.count == 1, "\(report.errors)")
    }
}
