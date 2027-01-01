import Foundation

@main struct Checks {
    static func main() throws {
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
        try hidden(folder.appendingPathComponent("Hidden"))
        try packages(folder.appendingPathComponent("Packages"))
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
}
