#if os(macOS)
import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

struct PaletteColor: Equatable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    var hex: String {
        String(format: "#%02X%02X%02X", red, green, blue)
    }

    @MainActor
    var nsColor: NSColor {
        NSColor(
            calibratedRed: CGFloat(red) / 255,
            green: CGFloat(green) / 255,
            blue: CGFloat(blue) / 255,
            alpha: 1
        )
    }
}

actor MediaPaletteCache {
    static let shared = MediaPaletteCache()

    private var cache: [String: [PaletteColor]] = [:]
    private var jobs: [String: Task<[PaletteColor], Never>] = [:]

    func palette(for media: CollectedPostMedia) async -> [PaletteColor] {
        let key = media.url.standardizedFileURL.path
        if let cached = cache[key] { return cached }
        if let job = jobs[key] { return await job.value }

        let job = Task.detached(priority: .utility) {
            switch media.kind {
            case .image:
                return Self.imagePalette(url: media.url, seed: key)
            case .video:
                return await Self.videoPalette(url: media.url, seed: key)
            }
        }
        jobs[key] = job
        let palette = await job.value
        jobs[key] = nil
        if palette.count == 6 { cache[key] = palette }
        return palette
    }

    private struct OKLab: Sendable {
        var lightness: Double
        var a: Double
        var b: Double
    }

    private static func imagePalette(url: URL, seed: String) -> [PaletteColor] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: 96
                ] as CFDictionary
              ) else { return [] }
        return cluster(sample(image: image), count: 6, seed: seed)
    }

    private static func videoPalette(url: URL, seed: String) async -> [PaletteColor] {
        let asset = AVURLAsset(url: url)
        guard let loadedDuration = try? await asset.load(.duration) else { return [] }
        let duration = loadedDuration.seconds
        guard duration.isFinite, duration > 0 else { return [] }

        let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        var frameRate = 30.0
        if let track = tracks.first,
           let nominalFrameRate = try? await track.load(.nominalFrameRate),
           nominalFrameRate > 0 {
            frameRate = Double(nominalFrameRate)
        }
        let estimatedFrameCount = max(Int((duration * frameRate).rounded()), 1)
        let sampleCount = min(240, max(15, Int(ceil(Double(estimatedFrameCount) * 0.1))))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 64, height: 64)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)

        var points: [OKLab] = []
        points.reserveCapacity(sampleCount * 256)
        for index in 0..<sampleCount {
            guard !Task.isCancelled else { return [] }
            let seconds = min(duration - 0.01, duration * (Double(index) + 0.5) / Double(sampleCount))
            let time = CMTime(seconds: max(seconds, 0), preferredTimescale: 600)
            if let image = await generatedImage(using: generator, at: time) {
                let samples = autoreleasepool { sample(image: image) }
                points.append(contentsOf: samples)
            }
        }
        return cluster(points, count: 6, seed: seed)
    }

    private static func generatedImage(
        using generator: AVAssetImageGenerator,
        at time: CMTime
    ) async -> CGImage? {
        await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { image, _, error in
                continuation.resume(returning: error == nil ? image : nil)
            }
        }
    }

    private static func sample(image: CGImage) -> [OKLab] {
        let width = 64
        let height = 64
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var points: [OKLab] = []
        points.reserveCapacity(256)
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                let offset = y * bytesPerRow + x * 4
                guard pixels[offset + 3] >= 128 else { continue }
                points.append(rgbToOKLab(red: pixels[offset], green: pixels[offset + 1], blue: pixels[offset + 2]))
            }
        }
        return points
    }

    private static func rgbToOKLab(red: UInt8, green: UInt8, blue: UInt8) -> OKLab {
        func linear(_ value: UInt8) -> Double {
            let channel = Double(value) / 255
            return channel <= 0.04045
                ? channel / 12.92
                : pow((channel + 0.055) / 1.055, 2.4)
        }
        let r = linear(red)
        let g = linear(green)
        let b = linear(blue)
        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
        let lRoot = cbrt(l)
        let mRoot = cbrt(m)
        let sRoot = cbrt(s)
        return OKLab(
            lightness: 0.2104542553 * lRoot + 0.793617785 * mRoot - 0.0040720468 * sRoot,
            a: 1.9779984951 * lRoot - 2.428592205 * mRoot + 0.4505937099 * sRoot,
            b: 0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.808675766 * sRoot
        )
    }

    private static func cluster(_ points: [OKLab], count: Int, seed: String) -> [PaletteColor] {
        guard !points.isEmpty else { return [] }
        var random = SeededRandom(seed: seed)
        var centroids = [points[random.nextIndex(upperBound: points.count)]]

        while centroids.count < count {
            let distances = points.map { point in
                centroids.map { distance(point, $0) }.min() ?? 0
            }
            let total = distances.reduce(0, +)
            if total <= 0 {
                centroids.append(points[centroids.count % points.count])
                continue
            }
            var threshold = random.nextUnit() * total
            var selected = points[centroids.count % points.count]
            for (index, value) in distances.enumerated() {
                threshold -= value
                if threshold <= 0 {
                    selected = points[index]
                    break
                }
            }
            centroids.append(selected)
        }

        var counts = [Int](repeating: 0, count: count)
        for _ in 0..<12 {
            var sums = [OKLab](repeating: OKLab(lightness: 0, a: 0, b: 0), count: count)
            counts = [Int](repeating: 0, count: count)
            for point in points {
                let nearest = centroids.indices.min {
                    distance(point, centroids[$0]) < distance(point, centroids[$1])
                } ?? 0
                counts[nearest] += 1
                sums[nearest].lightness += point.lightness
                sums[nearest].a += point.a
                sums[nearest].b += point.b
            }
            for index in centroids.indices where counts[index] > 0 {
                let divisor = Double(counts[index])
                centroids[index] = OKLab(
                    lightness: sums[index].lightness / divisor,
                    a: sums[index].a / divisor,
                    b: sums[index].b / divisor
                )
            }
        }

        return centroids.indices
            .sorted { counts[$0] > counts[$1] }
            .map { oklabToColor(centroids[$0]) }
    }

    private static func distance(_ first: OKLab, _ second: OKLab) -> Double {
        pow(first.lightness - second.lightness, 2) +
            pow(first.a - second.a, 2) +
            pow(first.b - second.b, 2)
    }

    private static func oklabToColor(_ color: OKLab) -> PaletteColor {
        let lRoot = color.lightness + 0.3963377774 * color.a + 0.2158037573 * color.b
        let mRoot = color.lightness - 0.1055613458 * color.a - 0.0638541728 * color.b
        let sRoot = color.lightness - 0.0894841775 * color.a - 1.291485548 * color.b
        let l = pow(lRoot, 3)
        let m = pow(mRoot, 3)
        let s = pow(sRoot, 3)

        func srgb(_ value: Double) -> UInt8 {
            let channel = value <= 0.0031308
                ? 12.92 * value
                : 1.055 * pow(max(value, 0), 1 / 2.4) - 0.055
            return UInt8((min(max(channel, 0), 1) * 255).rounded())
        }
        return PaletteColor(
            red: srgb(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
            green: srgb(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
            blue: srgb(-0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s)
        )
    }

    private struct SeededRandom {
        private var state: UInt64 = 2_166_136_261

        init(seed: String) {
            for byte in seed.utf8 {
                state ^= UInt64(byte)
                state = state &* 16_777_619
            }
        }

        mutating func nextUnit() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
            value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
            value ^= value >> 31
            return Double(value) / Double(UInt64.max)
        }

        mutating func nextIndex(upperBound: Int) -> Int {
            min(Int(nextUnit() * Double(upperBound)), upperBound - 1)
        }
    }
}
#endif
