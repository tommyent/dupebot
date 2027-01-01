import Foundation

guard CommandLine.arguments.count >= 3, let mode = Mode(rawValue: CommandLine.arguments[1]) else { exit(2) }
let result = ScannerEngine().run(roots: Array(CommandLine.arguments.dropFirst(2)), mode: mode)
for group in result.groups {
    for file in group { print(file.path) }
    print()
}
if !result.errors.isEmpty {
    FileHandle.standardError.write(Data(result.errors.prefix(3).joined(separator: "\n").utf8))
    exit(1)
}
