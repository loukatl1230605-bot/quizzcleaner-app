import AVFoundation
import Foundation
import Photos

struct VideoCompressionResult {
    let outputURL: URL
    let originalBytes: Int64
    let compressedBytes: Int64

    var savedBytes: Int64 {
        max(0, originalBytes - compressedBytes)
    }

    var savedPercent: Int {
        guard originalBytes > 0 else { return 0 }
        return max(0, min(99, Int((Double(savedBytes) / Double(originalBytes) * 100.0).rounded())))
    }
}

@MainActor
final class VideoCompressorService: ObservableObject {
    @Published private(set) var isCompressing: Bool = false
    @Published private(set) var progress: Double = 0.0
    @Published private(set) var statusLabel: String = ""
    @Published private(set) var latestResult: VideoCompressionResult? = nil
    @Published private(set) var errorMessage: String? = nil

    private var activeSession: AVAssetExportSession?
    private var progressTimer: Timer?

    func reset() {
        cancel()
        if let url = latestResult?.outputURL {
            try? FileManager.default.removeItem(at: url)
        }
        latestResult = nil
        errorMessage = nil
        progress = 0
        statusLabel = ""
    }

    func cancel() {
        progressTimer?.invalidate()
        progressTimer = nil
        activeSession?.cancelExport()
        activeSession = nil
        isCompressing = false
    }

    func compress(item: MediaItem, preset: VideoCompressionPreset) async {
        reset()
        isCompressing = true
        progress = 0.04
        statusLabel = "Video wird aus der Mediathek geladen…"

        let onDownloadProgress: @Sendable (Double) -> Void = { [weak self] dlProgress in
            Task { @MainActor in
                self?.progress = 0.04 + dlProgress * 0.16
                self?.statusLabel = "Lade Video aus iCloud (\(Int(dlProgress * 100)) %)…"
            }
        }

        // Step 1: Request AVAsset from PhotoKit (allows iCloud fetch if needed)
        let avAsset: AVAsset? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            options.progressHandler = { dlProgress, _, _, _ in
                onDownloadProgress(dlProgress)
            }

            PHImageManager.default().requestAVAsset(forVideo: item.asset, options: options) { asset, _, _ in
                continuation.resume(returning: asset)
            }
        }

        guard let avAsset else {
            isCompressing = false
            errorMessage = "Video konnte nicht geladen werden. Prüfe deine iCloud-Verbindung."
            return
        }

        // Determine actual original bytes if available from AVURLAsset
        var trueOriginalBytes = item.fileSize
        if let urlAsset = avAsset as? AVURLAsset,
           let attrs = try? FileManager.default.attributesOfItem(atPath: urlAsset.url.path),
           let sizeNum = attrs[.size] as? NSNumber,
           sizeNum.int64Value > 0 {
            trueOriginalBytes = sizeNum.int64Value
        }

        // Step 2: Pick best compatible export preset (without deprecated exportPresets(compatibleWith:))
        let desiredPresets: [String]
        switch preset {
        case .balanced1080p:
            desiredPresets = [
                AVAssetExportPresetHEVC1920x1080,
                AVAssetExportPreset1920x1080,
                AVAssetExportPreset1280x720,
                AVAssetExportPresetMediumQuality
            ]
        case .compact720p:
            desiredPresets = [
                AVAssetExportPreset1280x720,
                AVAssetExportPreset960x540,
                AVAssetExportPresetMediumQuality
            ]
        case .maximum540p:
            desiredPresets = [
                AVAssetExportPreset960x540,
                AVAssetExportPreset640x480,
                AVAssetExportPresetMediumQuality
            ]
        }

        var chosenPreset = AVAssetExportPresetMediumQuality
        for candidate in desiredPresets {
            let isCompat: Bool = await withCheckedContinuation { continuation in
                AVAssetExportSession.determineCompatibility(
                    ofExportPreset: candidate,
                    with: avAsset,
                    outputFileType: .mp4
                ) { ok in
                    continuation.resume(returning: ok)
                }
            }
            if isCompat {
                chosenPreset = candidate
                break
            }
        }

        guard let session = AVAssetExportSession(asset: avAsset, presetName: chosenPreset) else {
            isCompressing = false
            errorMessage = "Komprimierungs-Session konnte nicht gestartet werden."
            return
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quizz_compressed_\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        session.outputURL = outputURL
        session.outputFileType = session.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
        session.shouldOptimizeForNetworkUse = true

        activeSession = session
        statusLabel = "Komprimiere Video lokal auf dem iPhone…"
        progress = 0.20

        // Poll progress smoothly on main runloop
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let s = self.activeSession else { return }
                let mapped = 0.20 + Double(s.progress) * 0.78
                self.progress = min(0.98, max(self.progress, mapped))
            }
        }

        // Step 3: Run export asynchronously
        nonisolated(unsafe) let exportSession = session
        let status: AVAssetExportSession.Status = await withCheckedContinuation { continuation in
            exportSession.exportAsynchronously {
                continuation.resume(returning: exportSession.status)
            }
        }

        progressTimer?.invalidate()
        progressTimer = nil
        activeSession = nil

        if status == .completed {
            let compressedSize: Int64
            if let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
               let sizeNum = attrs[.size] as? NSNumber {
                compressedSize = sizeNum.int64Value
            } else {
                compressedSize = 0
            }

            if compressedSize >= trueOriginalBytes && trueOriginalBytes > 0 {
                try? FileManager.default.removeItem(at: outputURL)
                isCompressing = false
                errorMessage = "Dieses Video ist bereits optimal komprimiert. Wähle ggf. eine kleinere Qualitätsstufe."
                return
            }

            progress = 1.0
            statusLabel = "Komprimierung fertig!"
            latestResult = VideoCompressionResult(
                outputURL: outputURL,
                originalBytes: trueOriginalBytes,
                compressedBytes: compressedSize
            )
            isCompressing = false
            CleanerHaptics.success()
        } else if status == .cancelled {
            try? FileManager.default.removeItem(at: outputURL)
            isCompressing = false
            statusLabel = "Abgebrochen"
        } else {
            try? FileManager.default.removeItem(at: outputURL)
            isCompressing = false
            errorMessage = session.error?.localizedDescription ?? "Fehler beim Komprimieren des Videos."
        }
    }

    /// Saves compressed file to Photos with original creation date & location, and optionally deletes original.
    func saveCompressed(
        originalItem: MediaItem,
        deleteOriginal: Bool,
        scanner: MediaScannerService,
        storageMonitor: StorageMonitorService
    ) async -> (success: Bool, message: String) {
        guard let result = latestResult else {
            return (false, "Kein komprimiertes Video vorhanden.")
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                if let req = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: result.outputURL) {
                    req.creationDate = originalItem.creationDate
                    req.location = originalItem.asset.location
                }
            }

            var finalMessage = "Komprimiertes Video gespeichert (\(CleanerFormat.bytes(result.compressedBytes)))."

            if deleteOriginal {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.deleteAssets([originalItem.asset] as NSArray)
                    }
                    scanner.removeItemAfterExternalDelete(id: originalItem.id)
                    storageMonitor.recordDeletion(bytes: result.savedBytes, count: 1)
                    finalMessage = "Original ersetzt! \(CleanerFormat.bytes(result.savedBytes)) gespart."
                } catch {
                    // User cancelled deleting the original, compressed version is still safely saved
                    finalMessage = "Komprimiertes Video gespeichert (Original wurde behalten)."
                }
            } else {
                storageMonitor.recordCompressionSavings(bytesSaved: result.savedBytes)
            }

            try? FileManager.default.removeItem(at: result.outputURL)
            latestResult = nil
            CleanerHaptics.success()
            return (true, finalMessage)
        } catch {
            return (false, "Speichern fehlgeschlagen: \(error.localizedDescription)")
        }
    }
}
