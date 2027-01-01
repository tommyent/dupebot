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
        do {
            _ = try Cleanup.move(file, keeping: keeper, exact: true, folder: destination)
            fatalError("overwrote destination")
        } catch { precondition(Cleanup.current(file)) }
        try Data("changed".utf8).write(to: keeper.url)
        do {
            _ = try Cleanup.move(file, keeping: keeper, exact: true, folder: nil)
            fatalError("accepted a changed keeper")
        } catch { precondition(Cleanup.current(file)) }
        let unavailable = ScannerEngine().run(roots: [folder.appendingPathComponent("missing").path], mode: .exact)
        precondition(!unavailable.errors.isEmpty)
        print("Move, restore, collision, changed keeper, overlapping roots and missing folder passed")
    }
}
