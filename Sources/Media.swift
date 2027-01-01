import Foundation
import ImageIO
import AVFAudio
import Accelerate

enum Media {
    // What a picture or a track is compared by. `shape` averages zero and has a length of one, so the product of two
    // is their correlation: 1 for the same pattern, about 0 for unrelated ones, whatever the brightness or volume.
    struct Signature {
        let shape: [Float]
        let color: [Float]    // pictures: the hue in a 4 by 4 grid, zero for gray at any brightness
        let measure: Double   // pictures: the logarithm of the aspect ratio. Tracks: seconds.

        // Nil when there is no pattern to compare, as in a blank page or a steady tone.
        init?(_ values: [Float], color: [Float] = [], measure: Double, least: Float) {
            let mean = vDSP.mean(values)
            let centered = vDSP.add(-mean, values)
            let length = vDSP.sumOfSquares(centered).squareRoot()
            guard length > least * Float(values.count).squareRoot() else { return nil }
            shape = vDSP.divide(centered, length)
            self.color = color
            self.measure = measure
        }
    }

    static func find(_ files: [Item], mode: Mode, progress: Progress) -> Report {
        let formats: Set<String> = mode == .images
            ? ["png","jpg","jpeg","heif","heic","tif","tiff","gif","webp","bmp","dng","avif"]
            : ["mp3","wav","aif","aiff","flac","m4a","aac","caf","alac"]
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
                    case .failure: result.errors.append(item.path)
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
        if mode == .audio { return abs(a.measure - b.measure) <= 1 }
        return abs(a.measure - b.measure) < 0.06 && vDSP.maximumMagnitude(vDSP.subtract(a.color, b.color)) < 0.06
    }
    static func limit(_ mode: Mode) -> Float { mode == .images ? 0.92 : 0.67 }

    // Each file joins the first set whose first file it matches. All scores come from one matrix product per block.
    private static func sets(_ list: [Signature], mode: Mode, progress: Progress) -> [[Int]] {
        guard let width = list.first?.shape.count else { return [] }
        let count = list.count, block = 256, least = limit(mode)
        let rows = list.flatMap(\.shape)
        var columns = [Float](repeating: 0, count: rows.count)
        vDSP_mtrans(rows, 1, &columns, 1, vDSP_Length(width), vDSP_Length(count))
        var scores = [Float](repeating: 0, count: block * count)
        var taken = [Bool](repeating: false, count: count), groups = [[Int]]()
        for start in stride(from: 0, to: count, by: block) {
            if progress.isCancelled { return [] }
            let size = min(block, count - start)
            rows.withUnsafeBufferPointer {
                vDSP_mmul($0.baseAddress! + start * width, 1, columns, 1, &scores, 1, vDSP_Length(size), vDSP_Length(count), vDSP_Length(width))
            }
            scores.withUnsafeBufferPointer { scores in
                for a in start..<start + size where !taken[a] {
                    var group = [a]
                    let row = (a - start) * count
                    for b in a + 1..<max(a + 1, count) where scores[row + b] >= least && !taken[b] && alike(list[a], list[b], mode: mode) {
                        group.append(b)
                        taken[b] = true
                    }
                    if group.count > 1 { groups.append(group) }
                }
            }
        }
        return groups
    }

    static func image(_ url: URL) throws -> Signature? {
        let side = 32, options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side * 3]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { throw CocoaError(.fileReadCorruptFile) }
        let area = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(area)
        context.interpolationQuality = .high
        context.draw(thumb, in: area)
        let bytes = UnsafeRawBufferPointer(start: data, count: side * side * 4)
        var gray = [Float](repeating: 0, count: side * side), color = [Float](repeating: 0, count: 48)
        for y in 0..<side { for x in 0..<side {
            let pixel = (y * side + x) * 4, cell = (y * 4 / side * 4 + x * 4 / side) * 3
            let r = Float(bytes[pixel]) / 255, g = Float(bytes[pixel + 1]) / 255, b = Float(bytes[pixel + 2]) / 255
            let share = 16 / Float(side * side), middle = (r + g + b) / 3
            gray[y * side + x] = 0.299 * r + 0.587 * g + 0.114 * b
            color[cell] += (r - middle) * share
            color[cell + 1] += (g - middle) * share
            color[cell + 2] += (b - middle) * share
        } }
        return Signature(gray, color: color, measure: log(Double(thumb.width) / Double(thumb.height)), least: 0.01)
    }

    private static let spectrum = vDSP_create_fftsetup(18, FFTRadix(kFFTRadix2))!

    // How strongly each of 48 notes sounds at 16 points along the track, compared with the rest of the same track.
    static func audio(_ url: URL) throws -> Signature? {
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate, channels = Int(file.processingFormat.channelCount)
        // A damaged header can claim any rate, even one that is not a number.
        guard (4000..<380_000).contains(rate) else { throw CocoaError(.fileReadCorruptFile) }
        let length = Int(rate * 0.68), points = 16, notes = 48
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
