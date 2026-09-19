//
//  ProminentColorsOKLab.swift
//
//  Dependency-free palette extraction using OKLab + k-means++.
//  Works with UIImage (iOS/tvOS/watchOS) and CGImage (macOS too).
//
//  Features:
//   - Extract 3/4/5 prominent colors sorted by pixel share
//   - Uses OKLab for clustering (perceptual-ish) and outputs sRGB
//   - Filters transparent pixels
//   - Downsamples for speed and optionally random-samples pixels
//   - Computes overall brightness (light/dark) + suggested black/white text contrast
//

import Foundation
import CoreGraphics

#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#endif

public nonisolated enum ProminentColorsOKLab {
    // MARK: - Public types

    public struct PaletteColor: Sendable {
        public let rgb: (r: UInt8, g: UInt8, b: UInt8)
        public let hex: String
        public let fraction: Double
        public let luminance: Double
        public let suggestedTextHex: String
        public let contrast: Double
    }

    public struct Result: Sendable {
        public let imageIsDark: Bool
        public let avgLuminance: Double
        public let dominantTextHex: String
        public let palette: [PaletteColor]
    }

    // MARK: - Public API

    /// Extract prominent colors from a CGImage.
    /// - Parameters:
    ///   - image: Input CGImage
    ///   - colorCount: 3, 4, or 5
    ///   - maxSize: Downsample so max(width,height) <= maxSize
    ///   - maxSamples: If more pixels than this, randomly sample
    ///   - seed: RNG seed for stable results
    ///   - alphaThreshold: Pixels with alpha < threshold are ignored
    public static func extract(
        from image: CGImage,
        colorCount: Int = 5,
        maxSize: Int = 256,
        maxSamples: Int = 120_000,
        seed: UInt64 = 0,
        alphaThreshold: UInt8 = 128
    ) -> Result {
        precondition(colorCount == 3 || colorCount == 4 || colorCount == 5, "colorCount must be 3, 4, or 5")
        let rgbaPixels = downsampleAndReadRGBA(image: image, maxSize: maxSize)
        let filtered = rgbaPixels.filter { $0.a >= alphaThreshold }
        if filtered.isEmpty {
            return Result(imageIsDark: true, avgLuminance: 0.0, dominantTextHex: "#FFFFFF", palette: [])
        }

        let sampled = samplePixelsIfNeeded(filtered, maxSamples: maxSamples, seed: seed)

        // Cluster in OKLab. Tiny images can have fewer pixels than the requested
        // color count; clamp k so kmeans doesn't trap.
        let k = min(colorCount, sampled.count)
        let X: [OKLab] = sampled.map { srgbToOKLab(r: $0.r, g: $0.g, b: $0.b) }
        // One k-means++ restart: for picking a single accent from 5 clusters,
        // extra restarts virtually never change the outcome.
        let (centroidsOK, labels) = kmeansOKLab(points: X, k: k, seed: seed, maxIter: 30, nInit: 1)

        // Count assignments
        var counts = Array(repeating: 0, count: k)
        for lbl in labels { counts[lbl] += 1 }

        // Convert centroids back to sRGB for output
        let centroidRGB: [(r: Double, g: Double, b: Double)] = centroidsOK.map { oklabToSRGB($0) }

        // Merge near-duplicate centroids (in RGB space) to avoid repeats
        let merged = mergeCloseColors(colors: centroidRGB, counts: counts, threshold: 22.0)

        // Sort by prominence
        let sorted = merged.sorted { $0.count > $1.count }
        let totalCount = max(1, sorted.reduce(0) { $0 + $1.count })

        var palette: [PaletteColor] = []
        palette.reserveCapacity(sorted.count)

        for item in sorted {
            let rgb8 = clampToUInt8(item.color)
            let hex = rgbToHex(rgb8.r, rgb8.g, rgb8.b)
            let lum = relativeLuminance(r: rgb8.r, g: rgb8.g, b: rgb8.b)
            let (textHex, cr) = bestTextColor(bgLuminance: lum)
            palette.append(
                PaletteColor(
                    rgb: (rgb8.r, rgb8.g, rgb8.b),
                    hex: hex,
                    fraction: Double(item.count) / Double(totalCount),
                    luminance: roundTo(lum, digits: 3),
                    suggestedTextHex: textHex,
                    contrast: roundTo(cr, digits: 2)
                )
            )
        }

        let avgLum = palette.reduce(0.0) { $0 + ($1.luminance * $1.fraction) }
        let dominantText = palette.first?.suggestedTextHex ?? "#FFFFFF"
        return Result(
            imageIsDark: avgLum < 0.5,
            avgLuminance: roundTo(avgLum, digits: 3),
            dominantTextHex: dominantText,
            palette: palette
        )
    }

    /// Convenience: extract from UIImage/NSImage
    public static func extract(
        from image: PlatformImage,
        colorCount: Int = 5,
        maxSize: Int = 256,
        maxSamples: Int = 120_000,
        seed: UInt64 = 0,
        alphaThreshold: UInt8 = 128
    ) -> Result {
        #if canImport(UIKit)
        guard let cg = image.cgImage else {
            return Result(imageIsDark: true, avgLuminance: 0.0, dominantTextHex: "#FFFFFF", palette: [])
        }
        return extract(from: cg, colorCount: colorCount, maxSize: maxSize, maxSamples: maxSamples, seed: seed, alphaThreshold: alphaThreshold)
        #elseif canImport(AppKit)
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return Result(imageIsDark: true, avgLuminance: 0.0, dominantTextHex: "#FFFFFF", palette: [])
        }
        return extract(from: cg, colorCount: colorCount, maxSize: maxSize, maxSamples: maxSamples, seed: seed, alphaThreshold: alphaThreshold)
        #endif
    }

    // MARK: - Internal pixel representation

    private struct RGBA {
        let r: UInt8
        let g: UInt8
        let b: UInt8
        let a: UInt8
    }

    // MARK: - Downsample + pixel read

    private static func downsampleAndReadRGBA(image: CGImage, maxSize: Int) -> [RGBA] {
        let srcW = image.width
        let srcH = image.height
        let scale = min(1.0, Double(maxSize) / Double(max(srcW, srcH)))
        let dstW = max(1, Int(Double(srcW) * scale))
        let dstH = max(1, Int(Double(srcH) * scale))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bytesPerPixel = 4
        let bytesPerRow = dstW * bytesPerPixel
        let bitsPerComponent = 8

        var raw = Array<UInt8>(repeating: 0, count: dstH * bytesPerRow)

        guard let ctx = CGContext(
            data: &raw,
            width: dstW,
            height: dstH,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return []
        }

        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))

        var pixels: [RGBA] = []
        pixels.reserveCapacity(dstW * dstH)

        for i in stride(from: 0, to: raw.count, by: 4) {
            pixels.append(RGBA(r: raw[i], g: raw[i + 1], b: raw[i + 2], a: raw[i + 3]))
        }
        return pixels
    }

    // MARK: - Sampling

    private static func samplePixelsIfNeeded(_ pixels: [RGBA], maxSamples: Int, seed: UInt64) -> [RGBA] {
        if pixels.count <= maxSamples { return pixels }
        var rng = SplitMix64(seed: seed)
        var result: [RGBA] = []
        result.reserveCapacity(maxSamples)

        // Reservoir sampling
        for i in 0..<pixels.count {
            if i < maxSamples {
                result.append(pixels[i])
            } else {
                let j = Int(rng.next() % UInt64(i + 1))
                if j < maxSamples {
                    result[j] = pixels[i]
                }
            }
        }
        return result
    }

    // MARK: - OKLab conversion

    private struct OKLab {
        var L: Double
        var a: Double
        var b: Double
    }

    private static func srgbToLinear01(_ c: Double) -> Double {
        if c <= 0.04045 { return c / 12.92 }
        return pow((c + 0.055) / 1.055, 2.4)
    }

    private static func linearToSrgb01(_ c: Double) -> Double {
        if c <= 0.0031308 { return 12.92 * c }
        return 1.055 * pow(max(0.0, c), 1.0 / 2.4) - 0.055
    }

    private static func srgbToOKLab(r: UInt8, g: UInt8, b: UInt8) -> OKLab {
        let r01 = Double(r) / 255.0
        let g01 = Double(g) / 255.0
        let b01 = Double(b) / 255.0

        let rl = srgbToLinear01(r01)
        let gl = srgbToLinear01(g01)
        let bl = srgbToLinear01(b01)

        // linear sRGB -> LMS
        let l = 0.4122214708 * rl + 0.5363325363 * gl + 0.0514459929 * bl
        let m = 0.2119034982 * rl + 0.6806995451 * gl + 0.1073969566 * bl
        let s = 0.0883024619 * rl + 0.2817188376 * gl + 0.6299787005 * bl

        let l_ = cbrt(l)
        let m_ = cbrt(m)
        let s_ = cbrt(s)

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let bb = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        return OKLab(L: L, a: a, b: bb)
    }

    private static func oklabToSRGB(_ c: OKLab) -> (r: Double, g: Double, b: Double) {
        let l_ = c.L + 0.3963377774 * c.a + 0.2158037573 * c.b
        let m_ = c.L - 0.1055613458 * c.a - 0.0638541728 * c.b
        let s_ = c.L - 0.0894841775 * c.a - 1.2914855480 * c.b

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        let rLin =  4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let gLin = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bLin = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        let r01 = linearToSrgb01(rLin)
        let g01 = linearToSrgb01(gLin)
        let b01 = linearToSrgb01(bLin)

        return (r: r01 * 255.0, g: g01 * 255.0, b: b01 * 255.0)
    }

    // MARK: - k-means++ in OKLab

    private static func kmeansOKLab(points: [OKLab], k: Int, seed: UInt64, maxIter: Int, nInit: Int) -> ([OKLab], [Int]) {
        precondition(points.count >= k)
        var rng = SplitMix64(seed: seed)

        var bestCentroids: [OKLab] = []
        var bestLabels: [Int] = []
        var bestInertia = Double.infinity

        for _ in 0..<nInit {
            let centroids0 = kmeansPPInit(points: points, k: k, rng: &rng)
            var centroids = centroids0
            var labels = Array(repeating: 0, count: points.count)

            for _ in 0..<maxIter {
                // Assign
                var changed = false
                for i in 0..<points.count {
                    let p = points[i]
                    var bestJ = 0
                    var bestD = squaredDistance(p, centroids[0])
                    if k > 1 {
                        for j in 1..<k {
                            let d = squaredDistance(p, centroids[j])
                            if d < bestD {
                                bestD = d
                                bestJ = j
                            }
                        }
                    }
                    if labels[i] != bestJ {
                        labels[i] = bestJ
                        changed = true
                    }
                }

                // Recompute
                var sumL = Array(repeating: 0.0, count: k)
                var suma = Array(repeating: 0.0, count: k)
                var sumb = Array(repeating: 0.0, count: k)
                var count = Array(repeating: 0, count: k)

                for i in 0..<points.count {
                    let j = labels[i]
                    let p = points[i]
                    sumL[j] += p.L
                    suma[j] += p.a
                    sumb[j] += p.b
                    count[j] += 1
                }

                var shift = 0.0
                for j in 0..<k {
                    let old = centroids[j]
                    if count[j] > 0 {
                        let inv = 1.0 / Double(count[j])
                        let newC = OKLab(L: sumL[j] * inv, a: suma[j] * inv, b: sumb[j] * inv)
                        shift += squaredDistance(old, newC)
                        centroids[j] = newC
                    } else {
                        // Re-seed empty cluster
                        let idx = Int(rng.next() % UInt64(points.count))
                        centroids[j] = points[idx]
                    }
                }

                if !changed || shift < 1e-6 { break }
            }

            // Inertia
            var inertia = 0.0
            for i in 0..<points.count {
                inertia += squaredDistance(points[i], centroids[labels[i]])
            }
            if inertia < bestInertia {
                bestInertia = inertia
                bestCentroids = centroids
                bestLabels = labels
            }
        }

        return (bestCentroids, bestLabels)
    }

    private static func kmeansPPInit(points: [OKLab], k: Int, rng: inout SplitMix64) -> [OKLab] {
        let n = points.count
        var centroids: [OKLab] = []
        centroids.reserveCapacity(k)

        let firstIndex = Int(rng.next() % UInt64(n))
        centroids.append(points[firstIndex])

        var d2 = Array(repeating: 0.0, count: n)
        for i in 0..<n {
            d2[i] = squaredDistance(points[i], centroids[0])
        }

        if k == 1 { return centroids }

        for _ in 1..<k {
            let sum = d2.reduce(0.0, +)
            let nextIndex: Int
            if !sum.isFinite || sum <= 0 {
                nextIndex = Int(rng.next() % UInt64(n))
            } else {
                // sample proportional to d2
                let target = (Double(rng.next()) / Double(UInt64.max)) * sum
                var acc = 0.0
                var idx = 0
                while idx < n {
                    acc += d2[idx]
                    if acc >= target { break }
                    idx += 1
                }
                nextIndex = min(idx, n - 1)
            }

            let c = points[nextIndex]
            centroids.append(c)

            // update min distances
            for i in 0..<n {
                let nd = squaredDistance(points[i], c)
                if nd < d2[i] { d2[i] = nd }
            }
        }

        return centroids
    }

    private static func squaredDistance(_ p: OKLab, _ q: OKLab) -> Double {
        let dL = p.L - q.L
        let da = p.a - q.a
        let db = p.b - q.b
        return dL*dL + da*da + db*db
    }

    // MARK: - Merge close colors (RGB space)

    private struct ColorCount {
        var color: (r: Double, g: Double, b: Double)
        var count: Int
    }

    private static func mergeCloseColors(colors: [(r: Double, g: Double, b: Double)], counts: [Int], threshold: Double) -> [ColorCount] {
        precondition(colors.count == counts.count)
        let n = colors.count
        let order = (0..<n).sorted { counts[$0] > counts[$1] }
        var used = Array(repeating: false, count: n)
        var merged: [ColorCount] = []
        merged.reserveCapacity(n)

        for ii in order {
            if used[ii] { continue }
            used[ii] = true
            var group: [Int] = [ii]

            for jj in order {
                if used[jj] { continue }
                if rgbDistance(colors[ii], colors[jj]) < threshold {
                    used[jj] = true
                    group.append(jj)
                }
            }

            let total = group.reduce(0) { $0 + counts[$1] }
            if total <= 0 { continue }

            var sumR = 0.0, sumG = 0.0, sumB = 0.0
            for idx in group {
                let w = Double(counts[idx])
                sumR += colors[idx].r * w
                sumG += colors[idx].g * w
                sumB += colors[idx].b * w
            }

            merged.append(ColorCount(
                color: (r: sumR / Double(total), g: sumG / Double(total), b: sumB / Double(total)),
                count: total
            ))
        }

        return merged
    }

    private static func rgbDistance(_ a: (r: Double, g: Double, b: Double), _ b: (r: Double, g: Double, b: Double)) -> Double {
        let dr = a.r - b.r
        let dg = a.g - b.g
        let db = a.b - b.b
        return sqrt(dr*dr + dg*dg + db*db)
    }

    private static func clampToUInt8(_ c: (r: Double, g: Double, b: Double)) -> (r: UInt8, g: UInt8, b: UInt8) {
        func clamp(_ x: Double) -> UInt8 {
            let v = Int((x.rounded()).clamped(to: 0...255))
            return UInt8(v)
        }
        return (r: clamp(c.r), g: clamp(c.g), b: clamp(c.b))
    }

    // MARK: - Luminance + contrast (WCAG)

    private static func relativeLuminance(r: UInt8, g: UInt8, b: UInt8) -> Double {
        func lin(_ u8: UInt8) -> Double {
            let c01 = Double(u8) / 255.0
            if c01 <= 0.04045 { return c01 / 12.92 }
            return pow((c01 + 0.055) / 1.055, 2.4)
        }
        let rl = lin(r), gl = lin(g), bl = lin(b)
        return 0.2126 * rl + 0.7152 * gl + 0.0722 * bl
    }

    private static func contrastRatio(_ L1: Double, _ L2: Double) -> Double {
        let hi = max(L1, L2)
        let lo = min(L1, L2)
        return (hi + 0.05) / (lo + 0.05)
    }

    private static func bestTextColor(bgLuminance: Double) -> (textHex: String, contrast: Double) {
        let crWhite = contrastRatio(1.0, bgLuminance)
        let crBlack = contrastRatio(bgLuminance, 0.0)
        if crWhite >= crBlack { return ("#FFFFFF", crWhite) }
        return ("#000000", crBlack)
    }

    // MARK: - Utilities

    private static func rgbToHex(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func roundTo(_ x: Double, digits: Int) -> Double {
        let p = pow(10.0, Double(digits))
        return (x * p).rounded() / p
    }

    // MARK: - RNG (SplitMix64)

    private struct SplitMix64 {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed &+ 0x9E3779B97F4A7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}

// MARK: - Small helpers

private extension Comparable {
    nonisolated func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

