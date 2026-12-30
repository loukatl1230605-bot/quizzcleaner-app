import CoreGraphics
import Foundation
import Photos
import Vision

struct TempPhotoAnalysis {
    let isTemp: Bool
    let kind: TempPhotoKind
    let reason: String
    let confidence: Int
}

/// On-Device AI Temporary / Disposable Photo Detector.
/// Finds short-lived photos people rarely need long-term:
/// Train/Event tickets & QR codes, photos of TV/computer screens, Homescreen & Lockscreen screenshots,
/// receipts/notes/whiteboards, and price tags / parking floor reminders — while protecting portraits & favorites.
enum TempPhotoDetector {

    private static let ticketKeywords: [String] = [
        "db navigator", "deutsche bahn", "ice ", "fahrkarte", "bahnticket", "deutschlandticket",
        "ticket", "boarding", "bordkarte", "eintrittskarte", "eventim", "sitzplatz", "wagen ",
        "gleis ", "abfahrt", "ankunft", "gültig bis", "valid until", "gate ", "seat ", "flight",
        "gutschein", "voucher", "rabattcode", "abholschein", "packstation", "sendungsnummer",
        "dhl", "hermes", "dpd", "ups", "qr-code", "einlass", "buchungscode", "reservierung"
    ]

    private static let receiptNoteKeywords: [String] = [
        "kassenbon", "quittung", "rechnung", "mwst", "ust", "brutto", "netto", "summe",
        "gesamtbetrag", "zu zahlen", "ec-karte", "barzahlung", "rückgeld", "kartenzahlung",
        "iban", "bic", "stundenplan", "hausaufgaben", "klausur", "passwort", "kennwort",
        "wlan", "wifi", "pin:", "puk:", "öffnungszeiten", "sprechzeiten", "artikelnummer",
        "einkaufsliste", "notizen", "zählerstand", "kwh"
    ]

    private static let quickSnapKeywords: [String] = [
        "parkhaus", "parkdeck", "parkplatz", "ebene ", "reihe ", "aktion", "angebot",
        "reduziert", "statt ", "uvp", "sonderpreis", "wochenangebot", "rabatt"
    ]

    private static let homescreenAppLabels: Set<String> = [
        "einstellungen", "settings", "kamera", "camera", "fotos", "photos",
        "nachrichten", "messages", "telefon", "phone", "safari", "whatsapp",
        "snapchat", "instagram", "tiktok", "spotify", "youtube", "app store",
        "wetter", "weather", "kalender", "calendar", "karten", "maps",
        "uhr", "clock", "mail", "notizen", "notes", "dateien", "files",
        "rechner", "calculator", "aktien", "wallet", "fitness", "health",
        "kurzbefehle", "discord", "netflix", "amazon", "paypal", "telefon",
        "kontakte", "facetime", "erinnerungen", "sprachmemos", "kompass"
    ]

    private static let screenSceneLabels: Set<String> = [
        "television", "monitor", "computer_monitor", "screen", "display",
        "laptop", "desktop_computer", "projector", "tv_monitor", "computer_screen",
        "electronic_display", "oscilloscope"
    ]

    private static let documentSceneLabels: Set<String> = [
        "receipt", "document", "text", "handwriting", "paper", "whiteboard",
        "blackboard", "chalkboard", "book_page", "menu", "invoice", "newspaper",
        "notebook", "magazine", "label", "sign", "screenshot", "diagram", "chart"
    ]

    private static let quickSnapSceneLabels: Set<String> = [
        "price_tag", "barcode", "qr_code", "shelf", "parking_meter",
        "meter", "gauge", "packaging", "cardboard_box", "shipping_box", "license_plate"
    ]

    /// Analyzes a single photo (320px–480px CGImage) in one batched Vision Neural Engine pass.
    static func analyze(
        cgImage: CGImage,
        isScreenshot: Bool,
        pixelWidth: Int,
        pixelHeight: Int,
        isAlreadyLockscreen: Bool
    ) -> TempPhotoAnalysis? {
        if isAlreadyLockscreen {
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .lockscreen,
                reason: "Sperrbildschirm-Foto",
                confidence: 95
            )
        }

        let isPortraitPhoneRatio: Bool = {
            guard pixelWidth > 0, pixelHeight > pixelWidth else { return false }
            let r = Double(pixelHeight) / Double(pixelWidth)
            return r >= 1.50 && r <= 2.45
        }()

        // Batch all lightweight Apple Neural Engine requests in ONE handler call!
        let classifyReq = VNClassifyImageRequest()
        let barcodeReq = VNDetectBarcodesRequest()
        let faceReq = VNDetectFaceRectanglesRequest()
        let textReq = VNRecognizeTextRequest()
        textReq.recognitionLevel = .fast
        textReq.recognitionLanguages = ["de-DE", "en-US"]
        textReq.usesLanguageCorrection = false
        textReq.minimumTextHeight = 0.012

        let rectReq = VNDetectRectanglesRequest()
        rectReq.minimumAspectRatio = 0.35
        rectReq.maximumAspectRatio = 0.95
        rectReq.minimumSize = 0.25
        rectReq.maximumObservations = 3

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([classifyReq, barcodeReq, faceReq, textReq, rectReq])
        } catch {
            return nil
        }

        let classifications = classifyReq.results ?? []
        let barcodes = barcodeReq.results ?? []
        let faces = faceReq.results ?? []
        let textObservations = textReq.results ?? []
        let rectangles = rectReq.results ?? []

        // Extract top classification identifiers & confidences
        var sceneScores: [String: Float] = [:]
        for c in classifications where c.confidence >= 0.18 {
            sceneScores[c.identifier.lowercased()] = c.confidence
        }

        let allLines = textObservations.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let fullTextLower = allLines.joined(separator: " ").lowercased()

        // Check if this is a prominent human portrait (protect selfies/friends unless it's a Homescreen!)
        let hasProminentHumanFace = faces.contains { box in
            box.boundingBox.width >= 0.15 || (box.boundingBox.width * box.boundingBox.height) >= 0.028
        }

        // ------------------------------------------------------------------
        // 1. HOMESCREEN SCREENSHOT DETECTION
        // ------------------------------------------------------------------
        if isScreenshot || isPortraitPhoneRatio {
            var matchedAppCount = 0
            var smallGridLabels = 0
            var hasSearchPill = false

            for obs in textObservations {
                guard let txt = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
                let lower = txt.lowercased()
                let box = obs.boundingBox

                if box.height <= 0.032 {
                    if homescreenAppLabels.contains(lower) {
                        matchedAppCount += 1
                    }
                    if txt.count >= 2 && txt.count <= 16 && !txt.contains("http") {
                        smallGridLabels += 1
                    }
                }
                if (lower == "suchen" || lower == "search") && box.midY >= 0.08 && box.midY <= 0.25 && box.midX >= 0.34 && box.midX <= 0.66 {
                    hasSearchPill = true
                }
            }

            if matchedAppCount >= 4 || (matchedAppCount >= 2 && hasSearchPill && smallGridLabels >= 5) || (isScreenshot && hasSearchPill && smallGridLabels >= 8) {
                return TempPhotoAnalysis(
                    isTemp: true,
                    kind: .homescreen,
                    reason: "Homescreen-Foto (\(matchedAppCount) Apps)",
                    confidence: min(97, 72 + matchedAppCount * 5)
                )
            }
        }

        // ------------------------------------------------------------------
        // 2. TICKETS, QR-CODES & BOARDING PASSES
        // ------------------------------------------------------------------
        let significantBarcode = barcodes.first { obs in
            let area = obs.boundingBox.width * obs.boundingBox.height
            return area >= 0.012
        }
        let ticketHits = ticketKeywords.filter { fullTextLower.contains($0) }

        if significantBarcode != nil && (!ticketHits.isEmpty || isScreenshot || allLines.count >= 2) {
            let reason = ticketHits.isEmpty ? "QR-Code / Barcode" : "Ticket / QR-Code"
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .ticketQR,
                reason: reason,
                confidence: ticketHits.isEmpty ? 84 : 96
            )
        }
        if ticketHits.count >= 2 {
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .ticketQR,
                reason: "Ticket / Fahrkarte",
                confidence: 91
            )
        }

        // Protect human portraits from non-screenshot temp classifications below
        if hasProminentHumanFace && !isScreenshot {
            return nil
        }

        // ------------------------------------------------------------------
        // 3. PHOTOGRAPHED TV / MONITOR / SCREEN
        // ------------------------------------------------------------------
        if !isScreenshot {
            let maxScreenConf = screenSceneLabels.compactMap { sceneScores[$0] }.max() ?? 0
            let hasBigScreenRect = rectangles.contains { r in
                (r.boundingBox.width * r.boundingBox.height) >= 0.18
            }

            if maxScreenConf >= 0.42 || (maxScreenConf >= 0.25 && hasBigScreenRect) {
                let rawPct = maxScreenConf * 100.0 + Float(hasBigScreenRect ? 18 : 0)
                let pct = Int(min(Float(96), max(Float(72), rawPct)))
                return TempPhotoAnalysis(
                    isTemp: true,
                    kind: .tvScreen,
                    reason: "Foto vom TV / Bildschirm",
                    confidence: pct
                )
            }
        }

        // ------------------------------------------------------------------
        // 4. RECEIPTS, NOTES, DOCUMENTS & WHITEBOARDS
        // ------------------------------------------------------------------
        let maxDocConf = documentSceneLabels.compactMap { sceneScores[$0] }.max() ?? 0
        let receiptHits = receiptNoteKeywords.filter { fullTextLower.contains($0) }
        let hasEuroPrice = fullTextLower.contains("€") || fullTextLower.contains("eur")

        if receiptHits.count >= 2 || (receiptHits.count >= 1 && (maxDocConf >= 0.25 || hasEuroPrice)) {
            let reason = (hasEuroPrice || receiptHits.contains("kassenbon") || receiptHits.contains("summe"))
                ? "Kassenbon / Rechnung"
                : "Zettel / Dokument"
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .notesReceipts,
                reason: reason,
                confidence: 90
            )
        }

        if !isScreenshot && maxDocConf >= 0.55 && allLines.count >= 6 {
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .notesReceipts,
                reason: "Abgeknipster Text / Zettel",
                confidence: Int(min(92, maxDocConf * 100))
            )
        }

        if !isScreenshot && allLines.count >= 14 && faces.isEmpty {
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .notesReceipts,
                reason: "Dokument / Notiz (\(allLines.count) Zeilen)",
                confidence: 80
            )
        }

        // ------------------------------------------------------------------
        // 5. QUICK DISPOSABLE SNAPS (PRICE TAGS, PARKING, PACKAGES, METERS)
        // ------------------------------------------------------------------
        let maxQuickConf = quickSnapSceneLabels.compactMap { sceneScores[$0] }.max() ?? 0
        let quickHits = quickSnapKeywords.filter { fullTextLower.contains($0) }

        if !quickHits.isEmpty && (hasEuroPrice || allLines.count >= 2) {
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .quickSnap,
                reason: quickHits.contains(where: { $0.contains("park") || $0.contains("ebene") }) ? "Parkplatz-Merker" : "Preisschild / Angebot",
                confidence: 83
            )
        }

        if !isScreenshot && maxQuickConf >= 0.52 && faces.isEmpty {
            return TempPhotoAnalysis(
                isTemp: true,
                kind: .quickSnap,
                reason: "Kurzlebiges Merk-Foto",
                confidence: Int(min(88, maxQuickConf * 100))
            )
        }

        return nil
    }
}
