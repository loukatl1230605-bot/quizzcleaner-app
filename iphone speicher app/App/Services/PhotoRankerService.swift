import CoreGraphics
import Foundation
import UIKit
import Vision

/// On-Device AI Photo Critic & Multi-Image Ranker.
/// Evaluates 1–10 photos locally using Apple Vision (Face Capture Quality, Attention Saliency,
/// Multi-Region Sharpness, Exposure Histogram, Color Harmony) and ranks them #1..#N with clear German feedback.
enum PhotoRankerService {

    static func rank(images: [UIImage]) async -> [PhotoRankResult] {
        guard !images.isEmpty else { return [] }

        return await Task.detached(priority: .userInitiated) { () -> [PhotoRankResult] in
            var rawResults: [PhotoRankResult] = []
            rawResults.reserveCapacity(images.count)

            for (index, img) in images.enumerated() {
                autoreleasepool {
                    let result = evaluateSingle(image: img, originalIndex: index)
                    rawResults.append(result)
                }
            }

            // Sort best score first
            var ranked = rawResults.sorted { $0.totalScore > $1.totalScore }

            // Enrich headlines relative to #1 winner when comparing multiple photos
            if ranked.count >= 2 {
                let topScore = ranked[0].totalScore
                ranked = ranked.enumerated().map { rankIdx, item in
                    let headline: String
                    if rankIdx == 0 {
                        headline = "🏆 Platz 1 — Klarer Favorit (\(item.totalScore)/100)"
                    } else if rankIdx == 1 && (topScore - item.totalScore) <= 5 {
                        headline = "🥈 Platz 2 — Sehr knapp dahinter (\(item.totalScore)/100)"
                    } else {
                        headline = "Platz \(rankIdx + 1) (\(item.totalScore)/100)"
                    }
                    return PhotoRankResult(
                        id: item.id,
                        originalIndex: item.originalIndex,
                        image: item.image,
                        totalScore: item.totalScore,
                        sharpnessScore: item.sharpnessScore,
                        lightingScore: item.lightingScore,
                        compositionScore: item.compositionScore,
                        colorScore: item.colorScore,
                        faceScore: item.faceScore,
                        hasFace: item.hasFace,
                        headline: headline,
                        verdict: item.verdict,
                        tips: item.tips
                    )
                }
            }

            return ranked
        }.value
    }

    private static func evaluateSingle(image: UIImage, originalIndex: Int) -> PhotoRankResult {
        let normalized = normalizeOrientation(image)
        guard let cgImage = normalized.cgImage else {
            return PhotoRankResult(
                id: UUID(),
                originalIndex: originalIndex,
                image: normalized,
                totalScore: 50,
                sharpnessScore: 50,
                lightingScore: 50,
                compositionScore: 50,
                colorScore: 50,
                faceScore: nil,
                hasFace: false,
                headline: "Bewertung (50/100)",
                verdict: "Das Bild konnte nur eingeschränkt analysiert werden.",
                tips: []
            )
        }

        // 1. Multi-Region Sharpness
        let blurInfo = BlurQualityAnalyzer.analyze(
            cgImage: cgImage,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            checkBlurFlag: false
        )
        let sharpnessScore = blurInfo.sharpnessScore

        // 2. Exposure, Dynamic Range & Color Harmony (200x200 RGBA sample)
        let colorMetrics = analyzeExposureAndColor(cgImage: cgImage)
        let lightingScore = colorMetrics.lightingScore
        let colorScore = colorMetrics.colorScore

        // 3. Vision Neural Analysis: Face Capture Quality + Attention Saliency Composition
        let faceQualityReq = VNDetectFaceCaptureQualityRequest()
        let saliencyReq = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        try? handler.perform([faceQualityReq, saliencyReq])

        let faces = faceQualityReq.results ?? []
        let hasFace = !faces.isEmpty
        var faceScore: Int? = nil

        if let mainFace = faces.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
            let quality = Double(mainFace.faceCaptureQuality ?? 0.55) // 0.0...1.0 Apple Neural Face Quality
            let box = mainFace.boundingBox
            // Framing bonus: face not cut off at image edges
            let wellFramed = box.minX > 0.03 && box.maxX < 0.97 && box.minY > 0.04 && box.maxY < 0.96
            let frameBonus = wellFramed ? 10.0 : -8.0
            let computed = Int((quality * 92.0 + frameBonus).rounded())
            faceScore = max(12, min(100, computed))
        }

        // 4. Composition Score from Attention-Based Saliency (Rule of Thirds + Clean Margins)
        var compositionScore = 68
        if let salObs = saliencyReq.results?.first,
           let mainObj = salObs.salientObjects?.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
            let box = mainObj.boundingBox
            let cx = Double(box.midX)
            let cy = Double(box.midY)
            let area = Double(box.width * box.height)

            // Distance to rule-of-thirds power points or pleasing center-upper focal point
            let powerPoints: [(Double, Double)] = [
                (0.333, 0.667), (0.667, 0.667),
                (0.333, 0.333), (0.667, 0.333),
                (0.500, 0.550)
            ]
            let bestDist = powerPoints.map { hypot(cx - $0.0, cy - $0.1) }.min() ?? 0.3
            let thirdsScore = max(0.0, 1.0 - (bestDist / 0.45)) * 45.0

            let areaScore: Double = (area >= 0.06 && area <= 0.65) ? 35.0 : 20.0
            let notClipped = box.minX > 0.01 && box.maxX < 0.99 && box.minY > 0.01 && box.maxY < 0.99
            let marginScore: Double = notClipped ? 20.0 : 8.0

            compositionScore = max(25, min(98, Int((thirdsScore + areaScore + marginScore).rounded())))
        }

        // 5. Weighted Composite Total Score
        let total: Double
        if let fScore = faceScore {
            total = Double(sharpnessScore) * 0.28
                + Double(fScore) * 0.30
                + Double(lightingScore) * 0.18
                + Double(compositionScore) * 0.12
                + Double(colorScore) * 0.12
        } else {
            total = Double(sharpnessScore) * 0.34
                + Double(lightingScore) * 0.24
                + Double(compositionScore) * 0.22
                + Double(colorScore) * 0.20
        }
        let totalScore = max(10, min(99, Int(total.rounded())))

        // 6. Build Honest German Verdict & Actionable Studio Tips
        var strengths: [String] = []
        var weaknesses: [String] = []
        var tips: [String] = []

        if sharpnessScore >= 72 {
            strengths.append("knackscharfer Fokus")
        } else if sharpnessScore < 42 {
            weaknesses.append("etwas weich / leicht verwackelt")
            tips.append("Im Foto-Studio leicht nachschärfen")
        }

        if let fScore = faceScore {
            if fScore >= 74 {
                strengths.append("starker Gesichts-Fokus & Ausdruck")
            } else if fScore < 48 {
                weaknesses.append("Gesicht wirkt ungünstig belichtet oder abgeschnitten")
            }
        }

        if lightingScore >= 75 {
            strengths.append("sehr ausgewogene Belichtung")
        } else if colorMetrics.isTooDark {
            weaknesses.append("etwas zu dunkel")
            tips.append("Im Studio Belichtung & Helligkeit etwas anheben")
        } else if colorMetrics.isTooBright {
            weaknesses.append("Stellen leicht überbelichtet")
            tips.append("Im Studio Belichtung leicht senken")
        }

        if compositionScore >= 78 {
            strengths.append("harmonische Bildkomposition")
        }

        if colorScore >= 76 {
            strengths.append("lebendige, stimmige Farben")
        } else if colorScore < 48 {
            tips.append("Mit Kontrast & Lebendigkeit im Studio auffrischen")
        }

        let verdict: String
        if !strengths.isEmpty && weaknesses.isEmpty {
            verdict = "Sehr starkes Bild: " + strengths.joined(separator: ", ") + "."
        } else if !strengths.isEmpty && !weaknesses.isEmpty {
            verdict = "Stark bei " + strengths.prefix(2).joined(separator: " & ") + ", aber " + weaknesses.joined(separator: " und ") + "."
        } else if !weaknesses.isEmpty {
            verdict = "Verbesserungspotenzial: " + weaknesses.joined(separator: ", ") + "."
        } else {
            verdict = "Solide, natürliche Aufnahme mit ausgewogener Gesamtqualität."
        }

        return PhotoRankResult(
            id: UUID(),
            originalIndex: originalIndex,
            image: normalized,
            totalScore: totalScore,
            sharpnessScore: sharpnessScore,
            lightingScore: lightingScore,
            compositionScore: compositionScore,
            colorScore: colorScore,
            faceScore: faceScore,
            hasFace: hasFace,
            headline: "KI-Bewertung (\(totalScore)/100)",
            verdict: verdict,
            tips: tips
        )
    }

    private struct ExposureColorMetrics {
        let lightingScore: Int
        let colorScore: Int
        let isTooDark: Bool
        let isTooBright: Bool
    }

    private static func analyzeExposureAndColor(cgImage: CGImage) -> ExposureColorMetrics {
        let side = 160
        var rgba = [UInt8](repeating: 0, count: side * side * 4)

        guard let ctx = CGContext(
            data: &rgba,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return ExposureColorMetrics(lightingScore: 70, colorScore: 70, isTooDark: false, isTooBright: false)
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        let pixelCount = Double(side * side)
        var lumSum = 0.0
        var lumSqSum = 0.0
        var satSum = 0.0
        var darkClipped = 0
        var brightClipped = 0

        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Double(rgba[i])
            let g = Double(rgba[i + 1])
            let b = Double(rgba[i + 2])
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            lumSum += lum
            lumSqSum += lum * lum

            if lum < 14 { darkClipped += 1 }
            if lum > 246 { brightClipped += 1 }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            if maxC > 10 {
                satSum += (maxC - minC) / maxC
            }
        }

        let meanLum = lumSum / pixelCount
        let stdLum = sqrt(max(0.0, (lumSqSum / pixelCount) - meanLum * meanLum))
        let meanSat = satSum / pixelCount
        let darkFrac = Double(darkClipped) / pixelCount
        let brightFrac = Double(brightClipped) / pixelCount

        // Exposure score: ideal mean ~128, dynamic range std ~52, low clipping
        let lumPenalty = abs(meanLum - 128.0) / 128.0 * 48.0
        let contrastBonus = min(22.0, max(0.0, (stdLum - 20.0) / 42.0 * 22.0))
        let clipPenalty = (max(0.0, darkFrac - 0.14) + max(0.0, brightFrac - 0.12)) * 95.0
        let lightingScore = max(15, min(98, Int((78.0 - lumPenalty + contrastBonus - clipPenalty).rounded())))

        // Color harmony: ideal natural saturation ~0.28..0.58 (neither washed-out gray nor nuclear oversaturated)
        let satIdealDist = abs(meanSat - 0.38)
        let satBase = max(0.0, 1.0 - satIdealDist / 0.48) * 65.0
        let colorScore = max(20, min(97, Int((30.0 + satBase + contrastBonus * 0.35).rounded())))

        return ExposureColorMetrics(
            lightingScore: lightingScore,
            colorScore: colorScore,
            isTooDark: meanLum < 72.0 || darkFrac > 0.32,
            isTooBright: meanLum > 196.0 || brightFrac > 0.28
        )
    }

    static func normalizeOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
