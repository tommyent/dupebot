import Foundation
import ImageIO
import AVFAudio
import Accelerate

enum Media {
    // What a picture or a track is compared by. `shape` averages zero and has a length of one, so the product of two
    // is their correlation: 1 for the same pattern, about 0 for unrelated ones, whatever the brightness or volume.
    struct Signature {
        let shape: [Float]
        let hues: [Float]     // pictures: the hue in a 16 by 16 grid, zero for gray at any brightness
        let color: [Float]    // pictures: the same in a 4 by 4 grid
        let measure: Double   // pictures: the logarithm of the aspect ratio. Tracks: seconds.
        let soft: [Float]     // pictures: `shape` a little blurred, for finding crops. Empty if nearly all of it is one spot.

        // Nil when there is no pattern to compare, as in a blank page or a steady tone.
        init?(_ values: [Float], hues: [Float] = [], measure: Double, least: Float) {
            guard let shape = pattern(values, least: least) else { return nil }
            self.shape = shape
            self.hues = hues
            color = coarse(hues)
            self.measure = measure
            // A light in the dark or a word on a plain ground looks like a crop of others of its kind.
            let spread = 1 / vDSP.sumOfSquares(vDSP.multiply(shape, shape))
            soft = hues.isEmpty || spread < 120 ? [] : pattern(blurred(shape), least: 0) ?? []
        }
    }

    private static func pattern(_ values: [Float], least: Float) -> [Float]? {
        let centered = vDSP.add(-vDSP.mean(values), values)
        let length = vDSP.sumOfSquares(centered).squareRoot()
        return length > least * Float(values.count).squareRoot() ? vDSP.divide(centered, length) : nil
    }

    static func find(_ files: [Item], mode: Mode, progress: Progress) -> Report {
        let formats: Set<String> = mode == .images
            ? ["png","jpg","jpeg","heif","heic","tif","tiff","gif","webp","bmp","dng","avif","psd","jp2","jxl","tga","jfif"]
            : ["mp3","wav","aif","aiff","aifc","flac","m4a","m4b","m4r","aac","caf","alac","ogg","oga","opus"]
        // Path order, so the same files always give the same sets.
        let items = files.filter { formats.contains(($0.name as NSString).pathExtension.lowercased()) }.sorted { $0.path < $1.path }
        progress.begin(mode == .images ? "Looking at pictures" : "Listening to tracks", total: Int64(items.count))
        var result = Report(count: items.count)
        var found = [(item: Item, signature: Signature)?](repeating: nil, count: items.count)
        let lock = NSLock(), workers = min(4, items.count)
        DispatchQueue.concurrentPerform(iterations: workers) { offset in
            for index in stride(from: offset, to: items.count, by: workers) {
                if progress.isCancelled { return }
                let item = items[index]
                let outcome = Result { try autoreleasepool { try mode == .images ? image(item.url) : audio(item.url) } }
                lock.withLock {
                    progress.completedUnitCount += 1
                    switch outcome {
                    case .success(let signature): found[index] = signature.map { (item, $0) }
                    case .failure: result.errors.append(item.path + " — macOS can’t open this file. It may be damaged.")
                    }
                }
            }
        }
        if progress.isCancelled { return result }
        result.errors.sort()
        let known = found.compactMap { $0 }
        result.groups = sets(known.map(\.signature), mode: mode, progress: progress).map { $0.map { known[$0].item } }
        return result
    }

    static func alike(_ a: Signature, _ b: Signature, mode: Mode) -> Bool {
        // A short loop or note has little to tell it from others in the same tempo or pitch, so it has to match better.
        if mode == .audio { return abs(a.measure - b.measure) <= 1 && (min(a.measure, b.measure) >= 40 || vDSP.dot(a.shape, b.shape) >= 0.9) }
        return abs(a.measure - b.measure) < 0.06 && vDSP.maximumMagnitude(vDSP.subtract(a.color, b.color)) < 0.06
    }
    static func limit(_ mode: Mode) -> Float { mode == .images ? 0.92 : 0.67 }

    // Whether one picture is the other with up to a tenth of its width or height cut off. Trims the sides of one, in
    // smaller and smaller steps, for as long as that brings it closer to the other.
    static func cropped(_ a: Signature, _ b: Signature) -> Bool {
        guard !a.soft.isEmpty, !b.soft.isEmpty, abs(a.measure - b.measure) < 0.06,
              vDSP.maximumMagnitude(vDSP.subtract(a.color, b.color)) < 0.12 else { return false }
        return [(a, b), (b, a)].contains { whole, part in
            var trim = [Float](repeating: 0, count: 4), best = vDSP.dot(whole.soft, part.soft)
            for step: Float in [0.03, 0.01, 0.005] {
                var closer = true
                while closer {
                    closer = false
                    for edge in 0..<4 { for change in [step, -step] {
                        var next = trim
                        next[edge] = max(0, next[edge] + change)
                        guard next != trim, next[0] + next[1] < 0.101, next[2] + next[3] < 0.101,
                              let left = pattern(cut(whole.soft[...], next), least: 0) else { continue }
                        let score = vDSP.dot(left, part.soft)
                        if score > best + 0.0005 { (best, trim, closer) = (score, next, true) }
                    } }
                }
                if best < 0.88 { return false }
            }
            let left = coarse(stride(from: 0, to: 768, by: 256).flatMap { cut(whole.hues[$0..<$0 + 256], trim) })
            return best >= 0.975 && vDSP.maximumMagnitude(vDSP.subtract(left, part.color)) < 0.065
        }
    }

    // A picture's pattern, and what trimming each of its sides changes in it, all at right angles to one another.
    private static func ways(_ soft: [Float]) -> [[Float]] {
        guard !soft.isEmpty else { return [] }
        return (0..<4).reduce(into: [soft]) { ways, edge in
            let (less, more) = (-0.02, 0.02) as (Float, Float)
            func moved(_ by: Float) -> [Float] { cut(soft[...], (0..<4).map { $0 == edge ? by : 0 }) }
            var change = vDSP.subtract(moved(more), moved(less))
            change = vDSP.add(-vDSP.mean(change), change)
            for way in ways { change = vDSP.subtract(change, vDSP.multiply(vDSP.dot(way, change), way)) }
            if let change = pattern(change, least: 0) { ways.append(change) }
        }
    }

    // Whether those make up most of another picture's pattern. Crops do, and this rules out the rest in far less time.
    private static func near(_ ways: [[Float]], _ soft: [Float]) -> Bool {
        guard !ways.isEmpty, !soft.isEmpty else { return false }
        var share: Float = 0
        for way in ways { let part = vDSP.dot(way, soft); share += part * part }
        return share >= 0.81
    }

    // The averages of 4 by 4 cells, for each color of a 16 by 16 grid.
    private static func coarse(_ hues: [Float]) -> [Float] {
        var color = [Float](repeating: 0, count: hues.count / 16)
        for at in hues.indices { color[at / 256 * 16 + at % 256 / 64 * 4 + at % 16 / 4] += hues[at] / 16 }
        return color
    }

    // A square grid without a share of its left, right, top and bottom, stretched back to its size.
    private static func cut(_ grid: ArraySlice<Float>, _ trim: [Float]) -> [Float] {
        let side = Int(Double(grid.count).squareRoot())
        // For each new point, the old one before it and how far past that it is.
        func places(_ low: Float, _ high: Float) -> [(Int, Float)] {
            (0..<side).map {
                let place = Float(side) * low + (Float($0) + 0.5) * (1 - low - high) - 0.5
                let whole = min(max(Int(place), 0), side - 2)
                return (whole, min(max(place - Float(whole), 0), 1))
            }
        }
        let columns = places(trim[0], trim[1]), rows = places(trim[2], trim[3])
        return grid.withUnsafeBufferPointer { grid in
            [Float](unsafeUninitializedCapacity: grid.count) { out, count in
                for (y, down) in rows { for (x, right) in columns {
                    let at = y * side + x
                    let above = grid[at] + (grid[at + 1] - grid[at]) * right
                    let below = grid[at + side] + (grid[at + side + 1] - grid[at + side]) * right
                    out[count] = above + (below - above) * down
                    count += 1
                } }
            }
        }
    }

    // Each point of a square grid mixed with its neighbors, 1 2 1 across and then down.
    private static func blurred(_ grid: [Float]) -> [Float] {
        let side = Int(Double(grid.count).squareRoot())
        func mixed(_ grid: [Float], _ step: Int, _ place: (Int) -> Int) -> [Float] {
            grid.indices.map {
                (grid[place($0) > 0 ? $0 - step : $0] + 2 * grid[$0] + grid[place($0) < side - 1 ? $0 + step : $0]) / 4
            }
        }
        return mixed(mixed(grid, 1) { $0 % side }, side) { $0 / side }
    }

    // Each file joins the first set whose first file it matches. A file left alone then joins the set of the file it is
    // most like, as a small copy of a crop can match the crop and not the full picture.
    private static func sets(_ list: [Signature], mode: Mode, progress: Progress) -> [[Int]] {
        // Pictures that are only a little alike get a second look, as one may be a crop of the other.
        let least = limit(mode), lowest = mode == .images ? 0.3 : least
        func matches(_ a: Int, _ rest: [Int], _ scores: [Float]) -> [Int] {
            var same = zip(rest, scores).map { $1 >= least && alike(list[a], list[$0], mode: mode) }
            if mode == .images && same.contains(false) {
                let ways = ways(list[a].soft)
                same.withUnsafeMutableBufferPointer { same in
                    DispatchQueue.concurrentPerform(iterations: rest.count) {
                        let b = list[rest[$0]]
                        if !same[$0] && near(ways, b.soft) { same[$0] = cropped(list[a], b) }
                    }
                }
            }
            return zip(rest, same).filter(\.1).map(\.0)
        }
        // All scores of some files against others come from one matrix product per block.
        func compare(_ files: [Int], _ others: [Int], _ body: (Int, UnsafeBufferPointer<Float>.SubSequence) -> Void) {
            guard let width = list.first?.shape.count, !files.isEmpty, !others.isEmpty else { return }
            let count = others.count, block = 256
            let rows = files.flatMap { list[$0].shape }
            var columns = others.flatMap { list[$0].shape }
            vDSP_mtrans(columns, 1, &columns, 1, vDSP_Length(width), vDSP_Length(count))
            var scores = [Float](repeating: 0, count: block * count)
            for start in stride(from: 0, to: files.count, by: block) where !progress.isCancelled {
                let size = min(block, files.count - start)
                rows.withUnsafeBufferPointer {
                    vDSP_mmul($0.baseAddress! + start * width, 1, columns, 1, &scores, 1, vDSP_Length(size), vDSP_Length(count), vDSP_Length(width))
                }
                scores.withUnsafeBufferPointer { scores in
                    for n in 0..<size where !progress.isCancelled { body(files[start + n], scores[n * count..<(n + 1) * count]) }
                }
                progress.completedUnitCount = Int64(files[start + size - 1] + 1)
            }
        }
        var home = [Int?](repeating: nil, count: list.count), groups = [[Int]]()
        progress.begin(mode == .images ? "Comparing pictures" : "Comparing tracks", total: Int64(list.count))
        compare(Array(list.indices), Array(list.indices)) { a, scores in
            guard home[a] == nil else { return }
            let rest = (a + 1..<max(a + 1, list.count)).filter { scores[scores.startIndex + $0] >= lowest && home[$0] == nil }
            let group = matches(a, rest, rest.map { scores[scores.startIndex + $0] })
            guard !group.isEmpty else { return }
            for b in [a] + group { home[b] = groups.count }
            groups.append([a] + group)
        }
        let members = list.indices.filter { home[$0] != nil }
        compare(list.indices.filter { home[$0] == nil }, members) { a, scores in
            let rest = members.indices.filter { scores[scores.startIndex + $0] >= lowest }
            let found = Set(matches(a, rest.map { members[$0] }, rest.map { scores[scores.startIndex + $0] }))
            guard let best = rest.filter({ found.contains(members[$0]) }).max(by: { scores[scores.startIndex + $0] < scores[scores.startIndex + $1] }) else { return }
            groups[home[members[best]]!].append(a)
        }
        return progress.isCancelled ? [] : groups
    }

    static func image(_ url: URL) throws -> Signature? {
        let side = 32, options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side * 3]
        // Animations and scans of several pages often start alike, so those are compared by the one in the middle.
        let several = ["gif", "tif", "tiff"].contains(url.pathExtension.lowercased())
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, several ? CGImageSourceGetCount(source) / 2 : 0, options as CFDictionary),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { throw CocoaError(.fileReadCorruptFile) }
        let area = CGRect(x: 0, y: 0, width: side, height: side)
        context.interpolationQuality = .high
        context.draw(thumb, in: area)
        let bytes = UnsafeRawBufferPointer(start: data, count: side * side * 4)
        // What is transparent counts as white, or as black behind a white logo.
        var light: Float = 0, cover: Float = 0
        for pixel in stride(from: 0, to: bytes.count, by: 4) {
            light += Float(bytes[pixel]) + Float(bytes[pixel + 1]) + Float(bytes[pixel + 2])
            cover += 3 * Float(bytes[pixel + 3])
        }
        let ground: Float = light > 0.8 * cover ? 0 : 1
        var gray = [Float](repeating: 0, count: side * side), hues = [Float](repeating: 0, count: 768)
        for y in 0..<side { for x in 0..<side {
            let pixel = (y * side + x) * 4, cell = y / 2 * 16 + x / 2
            let behind = ground * (1 - Float(bytes[pixel + 3]) / 255)
            let r = Float(bytes[pixel]) / 255 + behind, g = Float(bytes[pixel + 1]) / 255 + behind, b = Float(bytes[pixel + 2]) / 255 + behind
            let middle = (r + g + b) / 3
            gray[y * side + x] = 0.299 * r + 0.587 * g + 0.114 * b
            hues[cell] += (r - middle) / 4
            hues[cell + 256] += (g - middle) / 4
            hues[cell + 512] += (b - middle) / 4
        } }
        return Signature(gray, hues: hues, measure: log(Double(thumb.width) / Double(thumb.height)), least: 0.01)
    }

    private static let spectrum = vDSP_create_fftsetup(18, FFTRadix(kFFTRadix2))!

    // How strongly each of 48 notes sounds at 16 points along the track, compared with the rest of the same track.
    static func audio(_ url: URL) throws -> Signature? {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate, channels = Int(file.processingFormat.channelCount)
        // A damaged header can claim any rate, even one that is not a number.
        guard (4000...384_000).contains(rate) else { throw CocoaError(.fileReadCorruptFile) }
        // A quarter of a very short sound, so that there is something to hear change along it.
        let length = min(Int(rate * 0.68), max(2, Int(file.length / 4))), points = 16, notes = 48
        guard file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(length)),
              let samples = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        let power = vDSP_Length(ceil(log2(Double(length)))), size = 1 << Int(power)
        var table = [Float](repeating: 0, count: points * notes)
        var real = [Float](repeating: 0, count: size / 2), imaginary = real
        for point in 0..<points {
            file.framePosition = max(0, file.length - Int64(length)) * Int64(point + 1) / Int64(points + 1)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(length))
            let n = Int(buffer.frameLength)
            guard n > 1 else { continue }
            var mono = [Float](repeating: 0, count: size)
            for channel in 0..<channels { vDSP_vadd(mono, 1, samples[channel], 1, &mono, 1, vDSP_Length(n)) }
            let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
            vDSP_vmul(mono, 1, window, 1, &mono, 1, vDSP_Length(n))
            real.withUnsafeMutableBufferPointer { r in imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                mono.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(size / 2)) }
                vDSP_fft_zrip(spectrum, &split, 1, power, FFTDirection(FFT_FORWARD))
                for note in 0..<notes {
                    let middle = 110 * pow(2, Double(note) / 12)
                    let low = Int(middle * pow(2, -1.0 / 24) * Double(size) / rate), high = Int(middle * pow(2, 1.0 / 24) * Double(size) / rate)
                    guard low > 0, high < size / 2 else { continue }
                    var sum: Float = 0
                    for bin in low...high { sum += r[bin] * r[bin] + i[bin] * i[bin] }
                    table[point * notes + note] = sum.squareRoot()
                }
            } }
            // Each point counts the same, however loud it is.
            let row = point * notes..<(point + 1) * notes
            let loudness = vDSP.sumOfSquares(table[row]).squareRoot()
            if loudness > 0.01 { for k in row { table[k] /= loudness } } else { for k in row { table[k] = 0 } }
        }
        // Take away what sounds all through the track. What changes is what tells two recordings apart.
        for note in 0..<notes {
            var mean: Float = 0
            for point in 0..<points { mean += table[point * notes + note] / Float(points) }
            for point in 0..<points { table[point * notes + note] -= mean }
        }
        return Signature(table, measure: Double(file.length) / rate, least: 0.01)
    }
}
