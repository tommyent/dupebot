import Foundation
import ImageIO
import AVFAudio

enum Media {
    static func find(_ files: [Item], mode: Mode, progress: Progress) -> Report {
        let formats: Set<String> = mode == .images
            ? ["png","jpg","jpeg","heif","heic","tif","tiff","gif","webp","bmp","dng","avif"]
            : ["mp3","wav","aif","aiff","flac","m4a","aac","caf","alac"]
        let items = files.filter { formats.contains(($0.name as NSString).pathExtension.lowercased()) }
        progress.totalUnitCount = Int64(items.count)
        var result = Report(count: items.count)
        var buckets = [Int: [Int]]()
        var samples = [[Float]]()
        var groups = [[Item]]()
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: min(4, items.count)) { offset in
            for index in stride(from: offset, to: items.count, by: 4) {
                if progress.isCancelled { return }
                let item = items[index]
                let signature = autoreleasepool { mode == .images ? image(item.url) : audio(item.url) }
                lock.withLock {
                    progress.completedUnitCount += 1
                    guard let (bucket, sample) = signature else { result.errors.append(item.path); return }
                    for key in (bucket-1)...(bucket+1) {
                        for i in buckets[key] ?? [] {
                            var difference: Float = 0
                            for j in sample.indices { difference += abs(sample[j] - samples[i][j]) }
                            if difference < Float(sample.count) * (mode == .images ? 0.055 : 0.08) {
                                groups[i].append(item)
                                return
                            }
                        }
                    }
                    buckets[bucket, default: []].append(samples.count)
                    samples.append(sample)
                    groups.append([item])
                }
            }
        }
        result.groups = groups.filter { $0.count > 1 }
        return result
    }

    private static func image(_ url: URL) -> (Int, [Float])? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 48]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let context = CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8,
                                      bytesPerRow: 48, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(thumb, in: CGRect(x: 0, y: 0, width: 12, height: 12))
        let pixels = UnsafeRawBufferPointer(start: data, count: 576).map { Float($0) / 255 }
        return (Int(log2(Double(thumb.width) / Double(thumb.height)) * 10), pixels)
    }

    private static func audio(_ url: URL) -> (Int, [Float])? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096),
              let samples = buffer.floatChannelData?[0] else { return nil }
        var features = [Float]()
        for i in 1...16 {
            file.framePosition = file.length * Int64(i) / 17
            do { try file.read(into: buffer, frameCount: 4096) } catch { return nil }
            let n = Int(buffer.frameLength)
            guard n > 1 else { return nil }
            var energy: Float = 0
            var changes: Float = 0
            for j in 1..<n {
                energy += samples[j] * samples[j]
                if samples[j].sign != samples[j-1].sign { changes += 1 }
            }
            features.append(sqrt(energy / Float(n)))
            features.append(Float(file.processingFormat.sampleRate) * changes / Float(n) / 2000)
        }
        let peak = max(0.001, stride(from: 0, to: features.count, by: 2).map { features[$0] }.max() ?? 0)
        for i in stride(from: 0, to: features.count, by: 2) { features[i] /= peak }
        return (Int(Double(file.length) / file.processingFormat.sampleRate), features)
    }
}
