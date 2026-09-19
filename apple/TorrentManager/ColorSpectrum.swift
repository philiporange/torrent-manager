//
//  ColorSpectrum.swift
//  Books
//
//  Dominant-hue extraction via a streaming hue histogram with local-maxima
//  peak detection. A single pass over the downsampled bitmap accumulates, per
//  2°-wide hue bin, a count and a circular hue mean (sin/cos sums); achromatic
//  pixels are pooled separately. No per-pixel storage, no sorting of pixels —
//  a few KB of accumulators instead of a multi-megabyte pixel array.
//
//  Also hosts the shared hex/HSL color helpers used by the player UI.
//
//  Zero external dependencies — only Foundation + CoreGraphics.
//

import Foundation
import CoreGraphics

#if canImport(UIKit)
import UIKit
#endif

// MARK: - Constants

private nonisolated let csMaxLongestSide = 300
private nonisolated let csHueBinSize: Double = 2
private nonisolated let csHueBinCount = 180        // 360 / 2
private nonisolated let csAchromaticSatThreshold = 0.03  // 3 %
private nonisolated let csBwModeThreshold = 0.95         // 95 %
private nonisolated let csRedWrapStart: Double = 330

// MARK: - Public types

nonisolated struct CSHueEntry: Sendable {
    let hex: String
    let count: Int
}

// MARK: - Public API

nonisolated enum ColorSpectrum {

    /// Return the dominant hues as hex strings, found by detecting local
    /// maxima in the hue histogram. For mostly-grayscale images this returns a
    /// single achromatic entry, which downstream palette generation treats as
    /// "no usable hue" and replaces with its fallback palette.
    static func dominantHues(image: CGImage, n: Int = 10) -> [CSHueEntry] {
        guard let histogram = CSHistogram(image: image) else { return [] }
        return histogram.paletteColors(n: n)
    }

    #if canImport(UIKit)
    /// Convenience: dominant hues from UIImage.
    static func dominantHues(image: UIImage, n: Int = 10) -> [CSHueEntry] {
        guard let cg = image.cgImage else { return [] }
        return dominantHues(image: cg, n: n)
    }
    #endif
}

// MARK: - Histogram

/// Single-pass hue statistics for one image.
private nonisolated struct CSHistogram {
    private var binCounts = [Int](repeating: 0, count: csHueBinCount)
    private var binSin = [Double](repeating: 0, count: csHueBinCount)
    private var binCos = [Double](repeating: 0, count: csHueBinCount)
    private var achromaticCount = 0
    private var achromaticSumR = 0
    private var achromaticSumG = 0
    private var achromaticSumB = 0
    private var totalPixels = 0

    init?(image: CGImage) {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0 else { return nil }

        let scale = min(1.0, Double(csMaxLongestSide) / Double(max(srcW, srcH)))
        let dstW = max(1, Int(Double(srcW) * scale))
        let dstH = max(1, Int(Double(srcH) * scale))
        let bytesPerRow = dstW * 4

        var raw = [UInt8](repeating: 0, count: dstH * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: &raw,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))

        for i in stride(from: 0, to: raw.count, by: 4) {
            guard raw[i + 3] != 0 else { continue }

            let r = raw[i]
            let g = raw[i + 1]
            let b = raw[i + 2]
            totalPixels += 1

            let hsl = csRgbToHsl(r: r, g: g, b: b)
            if hsl.s < csAchromaticSatThreshold {
                achromaticCount += 1
                achromaticSumR += Int(r)
                achromaticSumG += Int(g)
                achromaticSumB += Int(b)
            } else {
                let bin = min(csHueBinCount - 1, Int(hsl.h / csHueBinSize))
                binCounts[bin] += 1
                let rad = hsl.h * .pi / 180
                binSin[bin] += sin(rad)
                binCos[bin] += cos(rad)
            }
        }

        guard totalPixels > 0 else { return nil }
    }

    func paletteColors(n: Int, minFraction: Double = 0.05) -> [CSHueEntry] {
        // Mostly-grayscale image: no usable hue peaks.
        let achromaticRatio = Double(achromaticCount) / Double(max(1, totalPixels))
        if achromaticRatio > csBwModeThreshold {
            return achromaticEntry().map { [$0] } ?? []
        }

        // Bins ordered by hue starting at the red wrap point (330°), matching
        // the spectrum layout the peak windows were tuned on.
        let order = (0..<csHueBinCount).sorted {
            csHueOrderKey(binCenter($0)) < csHueOrderKey(binCenter($1))
        }
        let counts = order.map { binCounts[$0] }

        guard let maxCount = counts.max(), maxCount > 0 else {
            return achromaticEntry().map { [$0] } ?? []
        }

        let threshold = Int(Double(maxCount) * minFraction)

        // Adaptive window, scaled to the span of significant bins.
        let significant = counts.indices.filter { counts[$0] >= threshold }
        let span: Int
        if significant.count >= 2 {
            span = significant.last! - significant.first! + 1
        } else {
            span = counts.count
        }
        let window = max(2, min(15, span / (2 * max(1, n))))

        // Local maxima above the threshold.
        var rawPeaks = [(index: Int, count: Int)]()
        for i in counts.indices where counts[i] >= threshold {
            let lo = max(0, i - window)
            let hi = min(counts.count, i + window + 1)
            var isMax = true
            for j in lo..<hi where counts[j] > counts[i] {
                isMax = false
                break
            }
            if isMax { rawPeaks.append((i, counts[i])) }
        }

        // Greedy non-maximum suppression, strongest peaks first.
        rawPeaks.sort { $0.count > $1.count }
        var peaks = [(index: Int, count: Int)]()
        var used = Set<Int>()
        for peak in rawPeaks {
            if used.contains(peak.index) { continue }
            peaks.append(peak)
            for j in (peak.index - window)...(peak.index + window) {
                used.insert(j)
            }
        }

        var results = peaks.prefix(n).map { peak -> CSHueEntry in
            let bin = order[peak.index]
            let rgb = csHueToRgb(hueDegrees: meanHue(ofBin: bin))
            return CSHueEntry(hex: csRgbToHex(rgb.r, rgb.g, rgb.b), count: peak.count)
        }

        if results.count < n, achromaticCount >= threshold, let entry = achromaticEntry() {
            results.append(entry)
        }

        return results
    }

    private func binCenter(_ bin: Int) -> Double {
        Double(bin) * csHueBinSize + csHueBinSize / 2
    }

    private func meanHue(ofBin bin: Int) -> Double {
        guard binCounts[bin] > 0 else { return binCenter(bin) }
        var mean = atan2(binSin[bin], binCos[bin]) * 180 / .pi
        if mean < 0 { mean += 360 }
        return mean
    }

    private func achromaticEntry() -> CSHueEntry? {
        guard achromaticCount > 0 else { return nil }
        let r = UInt8(achromaticSumR / achromaticCount)
        let g = UInt8(achromaticSumG / achromaticCount)
        let b = UInt8(achromaticSumB / achromaticCount)
        return CSHueEntry(hex: csRgbToHex(r, g, b), count: achromaticCount)
    }
}

// MARK: - Shared color helpers

/// Parses "#RRGGBB" / "RRGGBB" into 8-bit RGB components. Shared by all the
/// hex-consuming color code so the format is parsed in exactly one place.
nonisolated func csParseHexRGB(_ hex: String) -> (r: UInt8, g: UInt8, b: UInt8)? {
    var h = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    h = h.replacingOccurrences(of: "#", with: "")
    guard h.count == 6 else { return nil }

    var rgb: UInt64 = 0
    guard Scanner(string: h).scanHexInt64(&rgb) else { return nil }

    return (
        r: UInt8((rgb >> 16) & 0xFF),
        g: UInt8((rgb >> 8) & 0xFF),
        b: UInt8(rgb & 0xFF)
    )
}

nonisolated func csRgbToHsl(r: UInt8, g: UInt8, b: UInt8) -> (h: Double, s: Double, l: Double) {
    let rn = Double(r) / 255.0
    let gn = Double(g) / 255.0
    let bn = Double(b) / 255.0

    let mx = max(rn, gn, bn)
    let mn = min(rn, gn, bn)
    let delta = mx - mn
    let light = (mx + mn) / 2.0

    if delta == 0 {
        return (0, 0, light)
    }

    let sat = delta / (1.0 - abs(2.0 * light - 1.0))

    var hue: Double
    if mx == rn {
        hue = 60.0 * (((gn - bn) / delta).truncatingRemainder(dividingBy: 6))
    } else if mx == gn {
        hue = 60.0 * ((bn - rn) / delta + 2)
    } else {
        hue = 60.0 * ((rn - gn) / delta + 4)
    }
    if hue < 0 { hue += 360 }

    return (hue, sat, light)
}

nonisolated func csHslToRgb01(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
    let c = (1.0 - abs(2.0 * l - 1.0)) * s
    let hPrime = h * 6.0
    let x = c * (1.0 - abs(hPrime.truncatingRemainder(dividingBy: 2) - 1.0))
    let m = l - c / 2.0

    let (r1, g1, b1): (Double, Double, Double)
    switch Int(hPrime) {
    case 0: (r1, g1, b1) = (c, x, 0)
    case 1: (r1, g1, b1) = (x, c, 0)
    case 2: (r1, g1, b1) = (0, c, x)
    case 3: (r1, g1, b1) = (0, x, c)
    case 4: (r1, g1, b1) = (x, 0, c)
    default: (r1, g1, b1) = (c, 0, x)
    }
    return (r1 + m, g1 + m, b1 + m)
}

private nonisolated func csHueToRgb(hueDegrees: Double) -> (r: UInt8, g: UInt8, b: UInt8) {
    let h = hueDegrees / 360.0
    let (r, g, b) = csHslToRgb01(h: h, s: 1.0, l: 0.5)
    return (UInt8(csClamp01(r) * 255 + 0.5), UInt8(csClamp01(g) * 255 + 0.5), UInt8(csClamp01(b) * 255 + 0.5))
}

private nonisolated func csClamp01(_ v: Double) -> Double {
    min(max(v, 0), 1)
}

private nonisolated func csRgbToHex(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> String {
    String(format: "#%02x%02x%02x", r, g, b)
}

/// Order key placing hues on the spectrum starting from the red wrap point.
private nonisolated func csHueOrderKey(_ hue: Double) -> Double {
    let v = hue - csRedWrapStart + 360
    return v.truncatingRemainder(dividingBy: 360)
}
