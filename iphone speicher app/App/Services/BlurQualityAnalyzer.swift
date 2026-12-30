import CoreGraphics
import Foundation
import Vision

struct BlurAnalysisResult {
    let isDarkPocket: Bool
    let isTrulyBlurry: Bool
    let sharpnessScore: Int // 0 (extrem unscharf) ... 100 (knackscharf)
    let badgeText: String?
    let peakPatchLaplacian: Double
    let p95EdgeMagnitude: Double
}

/// Pro-Grade Multi-Region + Edge + Face-Aware Blur & Dark Photo Analyzer.
/// Designed specifically to catch genuinely out-of-focus / motion-blurred photos while
/// NOT falsely flagging Snapchat beauty filters, Portrait Mode bokeh, or text overlays.
enum BlurQualityAnalyzer {

    /// Computes clean sharpness & exposure quality metrics for any CGImage.
    /// When `checkBlurFlag` is true, also evaluates whether the image should be flagged as truly blurry/dark.
    static func analyze(
        cgImage: CGImage,
        pixelWidth: Int,
        pixelHeight: Int,
        sensitivity: BlurSensitivity = .balanced,
        checkBlurFlag: Bool = true
    ) -> BlurAnalysisResult {
        let side = 256
        var gray = [UInt8](repeating: 0, count: side * side)

        guard let ctx = CGContext(
            data: &gray,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return BlurAnalysisResult(
                isDarkPocket: false,
                isTrulyBlurry: false,
                sharpnessScore: 70,
                badgeText: nil,
                peakPatchLaplacian: 200,
                p95EdgeMagnitude: 80
            )
        }

        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        // 1. Global luminance statistics (detects pitch-black / pocket photos)
        var sum = 0.0
        var sqSum = 0.0
        let totalPixels = Double(side * side)
        for v in gray {
            let d = Double(v)
            sum += d
            sqSum += d * d
        }
        let meanLum = sum / totalPixels
        let stdDevLum = sqrt(max(0.0, (sqSum / totalPixels) - meanLum * meanLum))

        if meanLum < 14.0 && stdDevLum < 13.0 {
            return BlurAnalysisResult(
                isDarkPocket: true,
                isTrulyBlurry: false,
                sharpnessScore: 5,
                badgeText: "Dunkel / Tasche",
                peakPatchLaplacian: 0,
                p95EdgeMagnitude: 0
            )
        }

        // 2. 4x4 Multi-Patch Laplacian Variance & Sobel Edge Histogram
        // Portrait mode / Snapchat bokeh has soft background patches, BUT crisp foreground patches!
        // Truly blurry photos lack sharp detail in EVERY patch.
        let grid = 4
        let patchSize = side / grid // 64
        var patchLapVariances: [Double] = []
        patchLapVariances.reserveCapacity(grid * grid)

        var edgeHistogram = [Int](repeating: 0, count: 256)
        var totalEdgeSamples = 0

        for py in 0..<grid {
            for px in 0..<grid {
                let x0 = max(1, px * patchSize)
                let x1 = min(side - 2, (px + 1) * patchSize - 1)
                let y0 = max(1, py * patchSize)
                let y1 = min(side - 2, (py + 1) * patchSize - 1)

                var lapSum = 0.0
                var lapSqSum = 0.0
                var count = 0.0

                for y in y0...y1 {
                    let row = y * side
                    let rowUp = (y - 1) * side
                    let rowDown = (y + 1) * side
                    for x in x0...x1 {
                        let c = Int(gray[row + x])
                        let up = Int(gray[rowUp + x])
                        let down = Int(gray[rowDown + x])
                        let left = Int(gray[row + x - 1])
                        let right = Int(gray[row + x + 1])

                        let lap = Double(4 * c - up - down - left - right)
                        lapSum += lap
                        lapSqSum += lap * lap
                        count += 1

                        // Fast Sobel magnitude approximation on every 2nd pixel
                        if ((x + y) & 1) == 0 {
                            let ul = Int(gray[rowUp + x - 1])
                            let ur = Int(gray[rowUp + x + 1])
                            let dl = Int(gray[rowDown + x - 1])
                            let dr = Int(gray[rowDown + x + 1])
                            let gx = (ur + 2 * right + dr) - (ul + 2 * left + dl)
                            let gy = (dl + 2 * down + dr) - (ul + 2 * up + ur)
                            let mag = min(255, (abs(gx) + abs(gy)) >> 2)
                            edgeHistogram[mag] += 1
                            totalEdgeSamples += 1
                        }
                    }
                }

                if count > 0 {
                    let mean = lapSum / count
                    let variance = max(0.0, (lapSqSum / count) - mean * mean)
                    patchLapVariances.append(variance)
                }
            }
        }

        patchLapVariances.sort(by: >)
        // Average of the top 4 sharpest patches (top 25% of image)
        let topPatches = patchLapVariances.prefix(4)
        let peakPatchLap = topPatches.isEmpty ? 0.0 : topPatches.reduce(0.0, +) / Double(topPatches.count)

        // Compute 95th percentile edge sharpness (measures crispest real edges anywhere in frame)
        let p95Edge = Double(percentileFromHistogram(edgeHistogram, total: totalEdgeSamples, percentile: 0.95))

        // Normalize into intuitive 0..100 sharpness score
        let lapNorm = min(1.0, log1p(peakPatchLap) / log1p(950.0))
        let edgeNorm = min(1.0, p95Edge / 92.0)
        var sharpnessScore = Int(((lapNorm * 0.58 + edgeNorm * 0.42) * 100.0).rounded())
        sharpnessScore = max(0, min(100, sharpnessScore))

        guard checkBlurFlag else {
            return BlurAnalysisResult(
                isDarkPocket: false,
                isTrulyBlurry: false,
                sharpnessScore: sharpnessScore,
                badgeText: nil,
                peakPatchLaplacian: peakPatchLap,
                p95EdgeMagnitude: p95Edge
            )
        }

        // Thresholds by sensitivity
        let maxFlagScore: Int
        let maxPeakLap: Double
        let maxP95Edge: Double
        switch sensitivity {
        case .strict:
            maxFlagScore = 24
            maxPeakLap = 32.0
            maxP95Edge = 22.0
        case .balanced:
            maxFlagScore = 32
            maxPeakLap = 58.0
            maxP95Edge = 30.0
        case .sensitive:
            maxFlagScore = 40
            maxPeakLap = 92.0
            maxP95Edge = 38.0
        }

        // Quick reject: if any region has genuinely sharp edges or high Laplacian, NOT blurry!
        // This immediately protects Portrait bokeh & smooth studio backgrounds.
        guard sharpnessScore <= maxFlagScore && (peakPatchLap < maxPeakLap || p95Edge < maxP95Edge) else {
            return BlurAnalysisResult(
                isDarkPocket: false,
                isTrulyBlurry: false,
                sharpnessScore: sharpnessScore,
                badgeText: nil,
                peakPatchLaplacian: peakPatchLap,
                p95EdgeMagnitude: p95Edge
            )
        }

        // 3. Snapchat / Social Filter & Portrait Face Immunity Pass (only runs on the small candidate set!)
        let aspectRatio: Double = {
            guard pixelWidth > 0, pixelHeight > 0 else { return 1.0 }
            return Double(max(pixelWidth, pixelHeight)) / Double(min(pixelWidth, pixelHeight))
        }()
        let isStoryPortraitRatio = pixelHeight > pixelWidth && aspectRatio >= 1.68 && aspectRatio <= 2.25

        let faceReq = VNDetectFaceRectanglesRequest()
        let textReq = VNRecognizeTextRequest()
        textReq.recognitionLevel = .fast
        textReq.usesLanguageCorrection = false
        textReq.minimumTextHeight = 0.018

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try? handler.perform([faceReq, textReq])

        let faces = faceReq.results ?? []
        let textObs = textReq.results ?? []

        // Guard A: Snapchat / TikTok / Instagram Story snaps with crisp text captions or stickers
        // Snapchat beauty filters soften faces/backgrounds heavily, but overlay text/banners are crisp.
        if isStoryPortraitRatio && !textObs.isEmpty {
            return BlurAnalysisResult(
                isDarkPocket: false,
                isTrulyBlurry: false,
                sharpnessScore: max(sharpnessScore, 55),
                badgeText: nil,
                peakPatchLaplacian: peakPatchLap,
                p95EdgeMagnitude: p95Edge
            )
        }

        // Guard B: Face-Aware Eye Sharpness Check
        // Snapchat beauty filters smooth cheeks/forehead heavily, but eyes & lashes retain higher local sharpness.
        if let mainFace = faces.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
            let faceSharp = computeRegionLaplacian(in: gray, side: side, visionBox: mainFace.boundingBox)
            // If it's a vertical Story selfie (Snapchat/IG) and eyes/face still have readable detail, skip it!
            if isStoryPortraitRatio && faceSharp > 24.0 {
                return BlurAnalysisResult(
                    isDarkPocket: false,
                    isTrulyBlurry: false,
                    sharpnessScore: max(sharpnessScore, 50),
                    badgeText: nil,
                    peakPatchLaplacian: peakPatchLap,
                    p95EdgeMagnitude: p95Edge
                )
            }
            // Normal photo where face itself is actually sharp (background blurred intentionally) -> skip!
            if faceSharp > 65.0 {
                return BlurAnalysisResult(
                    isDarkPocket: false,
                    isTrulyBlurry: false,
                    sharpnessScore: max(sharpnessScore, 58),
                    badgeText: nil,
                    peakPatchLaplacian: peakPatchLap,
                    p95EdgeMagnitude: p95Edge
                )
            }
            // Confirmed blurry face!
            return BlurAnalysisResult(
                isDarkPocket: false,
                isTrulyBlurry: true,
                sharpnessScore: sharpnessScore,
                badgeText: "Unscharf (\(sharpnessScore)%)",
                peakPatchLaplacian: peakPatchLap,
                p95EdgeMagnitude: p95Edge
            )
        }

        // Guard C: Pure solid minimalist wallpapers / sky gradients have near-zero stdDev everywhere
        if stdDevLum < 16.0 && peakPatchLap < 6.0 {
            return BlurAnalysisResult(
                isDarkPocket: false,
                isTrulyBlurry: false,
                sharpnessScore: 45,
                badgeText: nil,
                peakPatchLaplacian: peakPatchLap,
                p95EdgeMagnitude: p95Edge
            )
        }

        return BlurAnalysisResult(
            isDarkPocket: false,
            isTrulyBlurry: true,
            sharpnessScore: sharpnessScore,
            badgeText: "Verwackelt (\(sharpnessScore)%)",
            peakPatchLaplacian: peakPatchLap,
            p95EdgeMagnitude: p95Edge
        )
    }

    // MARK: - Helpers

    private static func percentileFromHistogram(_ hist: [Int], total: Int, percentile: Double) -> Int {
        guard total > 0 else { return 0 }
        let target = Int(Double(total) * percentile)
        var acc = 0
        for i in 0..<hist.count {
            acc += hist[i]
            if acc >= target { return i }
        }
        return hist.count - 1
    }

    /// Computes Laplacian variance specifically inside a Vision bounding box (origin bottom-left).
    static func computeRegionLaplacian(in gray: [UInt8], side: Int, visionBox: CGRect) -> Double {
        let minX = max(1, Int(visionBox.minX * CGFloat(side)))
        let maxX = min(side - 2, Int(visionBox.maxX * CGFloat(side)))
        // Vision origin is bottom-left; our CGContext gray buffer also has row 0 at bottom (CGContext default)
        // Wait: CGContext draws image right-side up with y=0 at bottom in PDF/CoreGraphics coordinate space,
        // meaning row 0 in pixel memory is actually the TOP of the image. Flip Y from Vision bottom-left:
        let topY = max(1, Int((1.0 - visionBox.maxY) * CGFloat(side)))
        let botY = min(side - 2, Int((1.0 - visionBox.minY) * CGFloat(side)))
        guard maxX > minX, botY > topY else { return 0 }

        var sum = 0.0
        var sqSum = 0.0
        var count = 0.0

        for y in topY...botY {
            let row = y * side
            for x in minX...maxX {
                let c = Int(gray[row + x])
                let up = Int(gray[row - side + x])
                let down = Int(gray[row + side + x])
                let left = Int(gray[row + x - 1])
                let right = Int(gray[row + x + 1])
                let lap = Double(4 * c - up - down - left - right)
                sum += lap
                sqSum += lap * lap
                count += 1
            }
        }
        guard count > 0 else { return 0 }
        let mean = sum / count
        return max(0.0, (sqSum / count) - mean * mean)
    }
}
