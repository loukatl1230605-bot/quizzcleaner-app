import CoreGraphics
import Foundation
import Photos
import UIKit
import Vision

struct LockscreenAnalysisResult {
    let isLockscreen: Bool
    let confidence: Int
    let reasons: [String]
}

/// Multi-signal On-Device Lockscreen Screenshot Detector (iOS 16–26, German & English).
/// Combines Vision OCR layout geometry (giant centered clock, weekday/month date header,
/// lockscreen system phrases) with bottom Flashlight/Camera circular button detection.
enum LockscreenDetector {

    private static let knownPhoneWidths: Set<Int> = [
        640, 750, 828, 1080, 1125, 1170, 1179, 1206, 1242, 1260, 1284, 1290, 1320
    ]

    private static let dateKeywords: [String] = [
        // German weekdays & abbreviations
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag",
        "mo.", "di.", "mi.", "do.", "fr.", "sa.", "so.",
        // German months
        "januar", "februar", "märz", "maerz", "april", "mai", "juni", "juli",
        "august", "september", "oktober", "november", "dezember",
        "jan.", "feb.", "mär.", "apr.", "jun.", "jul.", "aug.", "sep.", "okt.", "nov.", "dez.",
        // English weekdays & months
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon,", "tue,", "wed,", "thu,", "fri,", "sat,", "sun,",
        "january", "february", "march", "june", "july", "october", "december"
    ]

    private static let lockPhrases: [String] = [
        "zum öffnen nach oben streichen",
        "nach oben streichen",
        "zum entsperren",
        "swipe up to open",
        "swipe up to unlock",
        "press home to open",
        "mitteilungszentrale",
        "notification center",
        "face id",
        "touch id",
        "code eingeben",
        "enter passcode",
        "notruf",
        "emergency",
        "% geladen",
        "% charged",
        "wird geladen"
    ]

    private static let negativeAppChromeHints: [String] = [
        "https://", "http://", "www.", "nachricht senden", "kommentar hinzufügen",
        "app store", "antworten", "teilen", "abonnieren"
    ]

    /// Fast pre-filter before running Vision OCR so non-lockscreen photos are skipped immediately.
    static func isCandidate(asset: PHAsset, thorough: Bool) -> Bool {
        guard asset.mediaType == .image else { return false }
        let w = asset.pixelWidth
        let h = asset.pixelHeight
        guard w > 0, h > w else { return false } // Lockscreens on iPhone are portrait

        let ratio = Double(h) / Double(w)
        guard ratio >= 1.50 && ratio <= 2.45 else { return false }

        if asset.mediaSubtypes.contains(.photoScreenshot) {
            return true
        }

        // In thorough mode, also check saved/shared lockscreen screenshots that lost the screenshot subtype flag
        if thorough {
            if knownPhoneWidths.contains(w) && ratio >= 1.72 && ratio <= 2.25 {
                return true
            }
        }
        return false
    }

    /// Runs on-device Vision OCR + bottom quick-button visual symmetry check on a medium thumbnail CGImage.
    static func analyze(cgImage: CGImage, isScreenshotSubtype: Bool) -> LockscreenAnalysisResult {
        var score = isScreenshotSubtype ? 15 : 5
        var reasons: [String] = []

        var hasBigClock = false
        var hasDateHeader = false
        var hasLockPhrase = false
        var hasPasscodeCombo = false
        var foundCodeEingeben = false
        var foundNotruf = false
        var negativeHits = 0

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["de-DE", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.011

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return LockscreenAnalysisResult(isLockscreen: false, confidence: 0, reasons: [])
        }

        let observations = request.results ?? []

        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let raw = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let lower = raw.lowercased()
            let box = obs.boundingBox // Vision origin: bottom-left (0..1)

            // 1. Giant centered digital Lockscreen clock (top half, big text height, centered)
            if !hasBigClock,
               box.midY >= 0.54 && box.midY <= 0.92,
               box.midX >= 0.22 && box.midX <= 0.78,
               box.height >= 0.044 {
                if matchesClockString(raw, boxHeight: box.height) {
                    hasBigClock = true
                    score += 55
                    reasons.append("Uhrzeit erkannt (\(cleanClockDisplay(raw)))")
                }
            }

            // 2. Date line right above clock (top band, centered)
            if !hasDateHeader,
               box.midY >= 0.70 && box.midY <= 0.95,
               box.midX >= 0.14 && box.midX <= 0.86,
               box.height >= 0.010 && box.height <= 0.070 {
                if matchesDateHeader(lower) {
                    hasDateHeader = true
                    score += 30
                    reasons.append("Datum oben")
                }
            }

            // 3. Characteristic Lockscreen UI phrases
            if lockPhrases.contains(where: { lower.contains($0) }) {
                if !hasLockPhrase {
                    hasLockPhrase = true
                    score += 35
                    reasons.append("Sperrbild-UI")
                }
            }

            if lower.contains("code eingeben") || lower.contains("enter passcode") {
                foundCodeEingeben = true
            }
            if lower.contains("notruf") || lower.contains("emergency") {
                foundNotruf = true
            }

            // 4. Negative filter for browser/chat/social app chrome
            if negativeAppChromeHints.contains(where: { lower.contains($0) }) {
                negativeHits += 1
            }
        }

        if foundCodeEingeben && foundNotruf {
            hasPasscodeCombo = true
            score += 30
            if !reasons.contains("Sperrbild-UI") {
                reasons.append("Code-Sperrbildschirm")
            }
        }

        if negativeHits > 0 && !hasBigClock && !hasPasscodeCombo {
            score -= 35
        }

        // 5. Visual check for bottom-left Flashlight & bottom-right Camera circular pills
        if hasBottomQuickActionButtons(in: cgImage) {
            score += 15
            reasons.append("Taschenlampe & Kamera")
        }

        let meetsStructuralRequirement = hasBigClock || (hasDateHeader && hasLockPhrase) || hasPasscodeCombo
        let clampedConfidence = max(0, min(99, score))
        let isLockscreen = meetsStructuralRequirement && clampedConfidence >= 65

        return LockscreenAnalysisResult(
            isLockscreen: isLockscreen,
            confidence: clampedConfidence,
            reasons: reasons
        )
    }

    // MARK: - Helpers

    private static func matchesClockString(_ text: String, boxHeight: CGFloat) -> Bool {
        let stripped = text
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "O", with: "0")
            .replacingOccurrences(of: "o", with: "0")

        // Standard HH:MM or H:MM or HH.MM
        let separators: [Character] = [":", ".", ";"]
        for sep in separators {
            let parts = stripped.split(separator: sep)
            if parts.count == 2,
               parts[0].count >= 1 && parts[0].count <= 2,
               parts[1].count == 2,
               let hour = Int(parts[0]),
               let minute = Int(parts[1]),
               (0...23).contains(hour),
               (0...59).contains(minute) {
                return true
            }
        }

        // Stylized Lockscreen fonts sometimes omit the colon in OCR (e.g. "0941" or "2215")
        if boxHeight >= 0.062, stripped.count == 4, stripped.allSatisfy(\.isNumber) {
            let hStr = stripped.prefix(2)
            let mStr = stripped.suffix(2)
            if let hour = Int(hStr), let minute = Int(mStr),
               (0...23).contains(hour), (0...59).contains(minute) {
                return true
            }
        }

        return false
    }

    private static func cleanClockDisplay(_ text: String) -> String {
        let compact = text.replacingOccurrences(of: " ", with: "")
        if compact.count == 4 && compact.allSatisfy(\.isNumber) {
            return "\(compact.prefix(2)):\(compact.suffix(2))"
        }
        return compact.replacingOccurrences(of: ".", with: ":")
    }

    private static func matchesDateHeader(_ lower: String) -> Bool {
        if dateKeywords.contains(where: { lower.contains($0) }) {
            return true
        }
        // Fallback: numeric date like "29.12." or "12/29"
        let digits = lower.filter(\.isNumber)
        if digits.count >= 2 && digits.count <= 4 && (lower.contains(".") || lower.contains(",")) {
            return lower.count <= 24
        }
        return false
    }

    /// Checks whether the bottom-left and bottom-right corners exhibit the symmetric translucent dark circles
    /// typical of iOS Lockscreen Flashlight & Camera quick-action buttons.
    private static func hasBottomQuickActionButtons(in cgImage: CGImage) -> Bool {
        let width = 120
        let height = 240
        var pixels = [UInt8](repeating: 0, count: width * height)

        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return false
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        func patchStats(cx: Int, cy: Int, radius: Int) -> (mean: Double, variance: Double) {
            var sum = 0.0
            var sqSum = 0.0
            var count = 0.0
            for y in max(0, cy - radius)...min(height - 1, cy + radius) {
                for x in max(0, cx - radius)...min(width - 1, cx + radius) {
                    let dx = x - cx
                    let dy = y - cy
                    if dx * dx + dy * dy <= radius * radius {
                        let v = Double(pixels[y * width + x])
                        sum += v
                        sqSum += v * v
                        count += 1
                    }
                }
            }
            guard count > 0 else { return (128, 0) }
            let mean = sum / count
            let variance = max(0, (sqSum / count) - mean * mean)
            return (mean, variance)
        }

        // In CGContext (origin bottom-left), bottom quick buttons sit near y ~ 0.10 * height
        let buttonY = Int(Double(height) * 0.105)
        let leftX = Int(Double(width) * 0.155)
        let rightX = Int(Double(width) * 0.845)
        let centerX = width / 2

        let leftBtn = patchStats(cx: leftX, cy: buttonY, radius: 6)
        let rightBtn = patchStats(cx: rightX, cy: buttonY, radius: 6)
        let midArea = patchStats(cx: centerX, cy: buttonY, radius: 8)

        // Symmetric brightness between left & right circles, noticeable icon contrast inside each button,
        // and different from the empty middle strip between them.
        let symmetric = abs(leftBtn.mean - rightBtn.mean) < 28.0
        let hasIconContrast = leftBtn.variance > 160.0 && rightBtn.variance > 160.0
        let distinctFromCenter = abs(((leftBtn.mean + rightBtn.mean) / 2.0) - midArea.mean) > 10.0

        return symmetric && hasIconContrast && distinctFromCenter
    }
}
