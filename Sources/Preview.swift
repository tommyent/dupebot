import SwiftUI
import UniformTypeIdentifiers
import QuickLookThumbnailing

enum PreviewContent {
    case text(String, Bool)
    case table([[String]])
    case archive(Int, [(String, Int64)])
    case icon

    static func read(_ item: Item) -> PreviewContent {
        let ext = (item.name as NSString).pathExtension.lowercased()
        return (try? item.read { fd -> PreviewContent in
            func block(_ offset: Int64, _ size: Int) throws -> Data {
                guard offset >= 0, size > 0, offset <= item.size - Int64(size) else { throw CocoaError(.fileReadCorruptFile) }
                var data = Data(count: size)
                let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, size, offset) }
                guard n == size else { throw CocoaError(.fileReadUnknown) }
                return data
            }
            if ["zip","jar","cbz","zipx"].contains(ext) {
                return try archive(size: item.size, block: block)
            }
            // Often plain bytes, but Quick Look draws the document and not its markup.
            if ext == "rtf" || ext == "pdf" { return .icon }
            let count = Int(min(item.size, 32 * 1024))
            let data = try block(0, count)
            let text: String
            if data.starts(with: [0xfe, 0xff]) || data.starts(with: [0xff, 0xfe]) {
                guard let value = String(data: data, encoding: .utf16) else { return .icon }
                text = value
            } else {
                guard !data.contains(where: { $0 < 9 || (14...31).contains($0) }) else { return .icon }
                let value = String(decoding: data, as: UTF8.self)
                guard value.prefix(2048).filter({ $0 == "\u{fffd}" }).count < 5 else { return .icon }
                text = value
            }
            if ext == "csv" || ext == "tsv" {
                return .table(records(text, separator: ext == "tsv" ? "\t" : csvSeparator(text)))
            }
            return .text(text, item.size > count)
        }) ?? .icon
    }

    private static func csvSeparator(_ text: String) -> Character {
        var commas = 0, semicolons = 0, quoted = false, start = true
        for c in text {
            if c == "\"" && (quoted || start) {
                quoted.toggle()
                start = !quoted
            } else if !quoted {
                if c.isNewline { break }
                if c == "," { commas += 1 }
                if c == ";" { semicolons += 1 }
                start = c == "," || c == ";"
            }
        }
        return semicolons > commas ? ";" : ","
    }

    static func records(_ text: String, separator: Character) -> [[String]] {
        var result = [[String]](), row = [String](), cell = ""
        var quoted = false, chars = text.makeIterator()
        while let c = chars.next(), result.count < 50 {
            if c == "\"" && (quoted || cell.isEmpty) {
                if quoted {
                    var look = chars
                    if look.next() == "\"" { cell.append(c); chars = look; continue }
                }
                quoted.toggle()
            } else if !quoted && (c == separator || c.isNewline) {
                if row.count < 12 { row.append(cell) }
                cell = ""
                if c.isNewline { result.append(row); row = [] }
            } else if cell.utf8.count < 240 { cell.append(c) }
        }
        if result.count < 50 && (!cell.isEmpty || !row.isEmpty) {
            if row.count < 12 { row.append(cell) }
            result.append(row)
        }
        return result
    }

    // Only read the ZIP directory. No extraction, even for a very large or encrypted entry.
    private static func archive(size: Int64, block: (Int64, Int) throws -> Data) throws -> PreviewContent {
        guard size >= 22 else { return .icon }
        let length = min(size, 65557)
        let tail = try block(size - length, Int(length))
        func number(_ data: Data, _ index: Int, _ bytes: Int = 4) -> Int {
            var value = 0
            for i in 0..<bytes { value |= Int(data[index+i]) << (8*i) }
            return value
        }
        guard let end = tail.range(of: Data([80,75,5,6]), options: .backwards)?.lowerBound,
              end + 22 <= tail.count, end + 22 + number(tail,end+20,2) == tail.count,
              number(tail,end+4) == 0 else { return .icon }
        let total = number(tail,end+10,2), start = number(tail,end+16), bytes = number(tail,end+12)
        guard total < 65535, start + bytes <= Int(size - length) + end else { return .icon }
        if total == 0 { return .archive(0, []) }
        let directory = try block(Int64(start), min(bytes, 131072))
        var entries = [(String, Int64)](), index = 0
        while entries.count < min(total, 100), index + 46 <= directory.count {
            guard number(directory,index) == 0x02014b50 else { return .icon }
            let count = number(directory,index+28,2), name = index+46
            guard name+count <= directory.count else { break }
            let path = String(decoding: directory[name..<(name+count)].prefix(512), as: UTF8.self)
            let size = number(directory,index+24)
            entries.append((path, size == 0xffffffff ? -1 : Int64(size)))
            index = name+count+number(directory,index+30,2)+number(directory,index+32,2)
        }
        return entries.isEmpty ? .icon : .archive(total, entries)
    }
}

private actor PreviewReader {
    static let shared = PreviewReader()
    func read(_ file: Item) -> PreviewContent {
        guard !Task.isCancelled else { return .icon }
        return PreviewContent.read(file)
    }
}

struct InlinePreview: View {
    let file: Item
    let kind: Kind
    @State private var content: PreviewContent?
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if kind == .image {
                FileImage(file: file, side: 1400)
            } else if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
            } else if let content {
                switch content {
                case let .text(text, truncated):
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: text).font(.system(.body, design: .monospaced))
                            .textSelection(.enabled).fixedSize().padding(12)
                    }.overlay(alignment: .bottomTrailing) {
                        if truncated { Text("First 32 KB").font(.caption).padding(5).background(.regularMaterial) }
                    }
                case let .table(rows):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Table preview · up to 50 rows and 12 columns").font(.caption).foregroundStyle(.secondary)
                        ScrollView([.horizontal, .vertical]) {
                            Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
                                ForEach(rows.indices, id: \.self) { i in
                                    GridRow {
                                        ForEach(rows[i].indices, id: \.self) { j in
                                            Text(verbatim: rows[i][j]).lineLimit(1).frame(maxWidth: 220, alignment: .leading)
                                                .padding(5).background(i == 0 ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.08))
                                        }
                                    }
                                }
                            }.textSelection(.enabled)
                        }
                    }.padding(10)
                case let .archive(count, entries):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "archivebox.fill").foregroundStyle(.orange)
                            Text("ZIP archive").bold()
                            Spacer()
                            Text(entries.count < count ? "First \(entries.count) of \(count) entries" : count == 1 ? "1 entry" : "\(count) entries")
                        }
                        Divider()
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 7) {
                                ForEach(entries.indices, id: \.self) { i in
                                    let (path, size) = entries[i]
                                    HStack {
                                        Image(systemName: path.hasSuffix("/") ? "folder.fill" : "doc").foregroundStyle(.secondary)
                                        Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path)
                                        Spacer()
                                        if size > 0 { Text(bytes(size)).foregroundStyle(.secondary) }
                                    }
                                }
                            }.font(.callout)
                        }
                    }.padding(12)
                case .icon:
                    VStack(spacing: 8) {
                        FileIcon(file: file, kind: kind).frame(width: 86, height: 86)
                        Text(kind == .folder ? "Matching folder tree" : kind == .app ? "Application bundle" : type.localizedDescription ?? file.name)
                            .font(.headline).lineLimit(1)
                        Text("Space for Quick Look").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else { ProgressView().controlSize(.small) }
        }.task {
            if kind == .image { return }
            if kind == .folder || kind == .app { content = .icon; return }
            let value = await PreviewReader.shared.read(file)
            guard !Task.isCancelled else { return }
            content = value
            if case .icon = value, kind != .archive {
                let request = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: 900, height: 700),
                                                          scale: 1, representationTypes: .thumbnail)
                let generator = QLThumbnailGenerator.shared
                thumbnail = await withTaskCancellationHandler {
                    try? await generator.generateBestRepresentation(for: request).cgImage
                } onCancel: { generator.cancel(request) }
            }
        }
    }

    private var type: UTType { UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data }
}

struct FileIcon: View {
    let file: Item
    let kind: Kind
    var body: some View {
        let type: UTType = kind == .folder ? .folder : kind == .app ? .applicationBundle :
            UTType(filenameExtension: (file.name as NSString).pathExtension) ?? .data
        Image(nsImage: NSWorkspace.shared.icon(for: type)).resizable().scaledToFit()
    }
}
