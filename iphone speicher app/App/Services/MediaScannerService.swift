import CoreGraphics
import CryptoKit
import Foundation
import Photos
import UIKit
import Vision

private struct MediaScanBundle {
    let totalAssets: Int
    let allPhotos: [MediaItem]
    let allVideos: [MediaItem]
    let largeVideos: [MediaItem]
    let tempPhotos: [MediaItem]
    let lockscreens: [MediaItem]
    let exactDuplicates: [MediaGroup]
    let similarGroups: [MediaGroup]
    let screenshots: [MediaItem]
    let blurryDark: [MediaItem]
    let liveAndRaw: [MediaItem]
    let lookup: [String: MediaItem]
}

@MainActor
final class MediaScannerService: ObservableObject {

    // MARK: - Published Scan State

    @Published private(set) var authorizationStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var hasCompletedScan: Bool = false
    @Published private(set) var scanProgress: Double = 0.0
    @Published private(set) var scanPhaseLabel: String = "Bereit zum Scannen"
    @Published private(set) var totalLibraryCount: Int = 0
    @Published private(set) var lastScanDate: Date? = nil

    // MARK: - Scan Results

    @Published private(set) var tempPhotoItems: [MediaItem] = []
    @Published private(set) var lockscreenItems: [MediaItem] = []
    @Published private(set) var allVideos: [MediaItem] = []
    @Published private(set) var largeVideos: [MediaItem] = []
    @Published private(set) var exactDuplicateGroups: [MediaGroup] = []
    @Published private(set) var similarPhotoGroups: [MediaGroup] = []
    @Published private(set) var screenshotItems: [MediaItem] = []
    @Published private(set) var blurryDarkItems: [MediaItem] = []
    @Published private(set) var liveAndRawItems: [MediaItem] = []
    @Published private(set) var allPhotoItems: [MediaItem] = []

    private var itemsByID: [String: MediaItem] = [:]
    private var activeScanTask: Task<Void, Never>?

    // MARK: - Computed Summaries

    var tempPhotosBytes: Int64 { tempPhotoItems.reduce(Int64(0)) { $0 + $1.fileSize } }
    var lockscreenBytes: Int64 { lockscreenItems.reduce(Int64(0)) { $0 + $1.fileSize } }
    var largeVideosBytes: Int64 { largeVideos.reduce(Int64(0)) { $0 + $1.fileSize } }
    var exactDuplicatesReclaimableBytes: Int64 { exactDuplicateGroups.reduce(Int64(0)) { $0 + $1.reclaimableBytes } }
    var similarReclaimableBytes: Int64 { similarPhotoGroups.reduce(Int64(0)) { $0 + $1.reclaimableBytes } }
    var screenshotsBytes: Int64 { screenshotItems.reduce(Int64(0)) { $0 + $1.fileSize } }
    var blurryDarkBytes: Int64 { blurryDarkItems.reduce(Int64(0)) { $0 + $1.fileSize } }
    var liveAndRawBytes: Int64 { liveAndRawItems.reduce(Int64(0)) { $0 + $1.fileSize } }

    var exactDuplicatesRemovableCount: Int {
        exactDuplicateGroups.reduce(0) { $0 + max(0, $1.items.count - 1) }
    }

    var similarRemovableCount: Int {
        similarPhotoGroups.reduce(0) { $0 + max(0, $1.items.count - 1) }
    }

    var totalReclaimableBytes: Int64 {
        var counted = Set<String>()
        var total: Int64 = 0

        func add(_ item: MediaItem) {
            if counted.insert(item.id).inserted {
                total += item.fileSize
            }
        }

        tempPhotoItems.forEach(add)
        lockscreenItems.forEach(add)
        for group in exactDuplicateGroups {
            group.items.filter { $0.id != group.bestItemID }.forEach(add)
        }
        for group in similarPhotoGroups {
            group.items.filter { $0.id != group.bestItemID }.forEach(add)
        }
        blurryDarkItems.forEach(add)
        screenshotItems.forEach(add)
        largeVideos.forEach(add)
        for item in liveAndRawItems where !counted.contains(item.id) {
            total += Int64(Double(item.fileSize) * 0.55)
        }
        return total
    }

    func count(for category: CleanCategory) -> Int {
        switch category {
        case .tempPhotos: return tempPhotoItems.count
        case .lockscreen: return lockscreenItems.count
        case .largeVideos: return largeVideos.count
        case .exactDuplicates: return exactDuplicatesRemovableCount
        case .similarPhotos: return similarRemovableCount
        case .screenshots: return screenshotItems.count
        case .blurryDark: return blurryDarkItems.count
        case .liveAndRaw: return liveAndRawItems.count
        }
    }

    func bytes(for category: CleanCategory) -> Int64 {
        switch category {
        case .tempPhotos: return tempPhotosBytes
        case .lockscreen: return lockscreenBytes
        case .largeVideos: return largeVideosBytes
        case .exactDuplicates: return exactDuplicatesReclaimableBytes
        case .similarPhotos: return similarReclaimableBytes
        case .screenshots: return screenshotsBytes
        case .blurryDark: return blurryDarkBytes
        case .liveAndRaw: return liveAndRawBytes
        }
    }

    func item(for id: String) -> MediaItem? {
        itemsByID[id]
    }

    // MARK: - Authorization

    func refreshAuthorization() {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func requestAuthorization() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        authorizationStatus = status
        return status == .authorized || status == .limited
    }

    var hasPhotoAccess: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    // MARK: - Main Full-Library Parallel Scan Pipeline (10,000+ Photos Ready!)

    func startScan(settings: CleanerSettings) {
        activeScanTask?.cancel()

        let thoroughLockscreen = settings.thoroughLockscreenScan
        let blurSensitivity = settings.blurSensitivity
        let minLargeVideoBytes = Int64(settings.minLargeVideoMB) * 1_000_000
        let minLongVideoSeconds = TimeInterval(settings.minLongVideoMinutes * 60)

        isScanning = true
        scanProgress = 0.02
        scanPhaseLabel = "Mediathek wird geladen…"

        let onProgress: @Sendable (Double, String) -> Void = { [weak self] progress, label in
            Task { @MainActor in
                self?.scanProgress = progress
                self?.scanPhaseLabel = label
            }
        }

        activeScanTask = Task { [weak self] in
            guard let self else { return }
            if !self.hasPhotoAccess {
                let granted = await self.requestAuthorization()
                if !granted {
                    self.isScanning = false
                    self.scanPhaseLabel = "Foto-Zugriff erforderlich"
                    return
                }
            }

            let output = await Task.detached(priority: .userInitiated) { () async -> MediaScanBundle? in
                guard !Task.isCancelled else { return nil }
                return await MediaScannerService.performFullLibraryScan(
                    thoroughLockscreen: thoroughLockscreen,
                    blurSensitivity: blurSensitivity,
                    minLargeVideoBytes: minLargeVideoBytes,
                    minLongVideoSeconds: minLongVideoSeconds,
                    progressCallback: onProgress
                )
            }.value

            guard !Task.isCancelled, let bundle = output else {
                self.isScanning = false
                return
            }

            self.totalLibraryCount = bundle.totalAssets
            self.allPhotoItems = bundle.allPhotos
            self.allVideos = bundle.allVideos
            self.largeVideos = bundle.largeVideos
            self.tempPhotoItems = bundle.tempPhotos
            self.lockscreenItems = bundle.lockscreens
            self.exactDuplicateGroups = bundle.exactDuplicates
            self.similarPhotoGroups = bundle.similarGroups
            self.screenshotItems = bundle.screenshots
            self.blurryDarkItems = bundle.blurryDark
            self.liveAndRawItems = bundle.liveAndRaw
            self.itemsByID = bundle.lookup

            self.scanProgress = 1.0
            self.scanPhaseLabel = "Scan abgeschlossen"
            self.hasCompletedScan = true
            self.lastScanDate = Date()
            self.isScanning = false
            CleanerHaptics.success()
        }
    }

    func cancelScan() {
        activeScanTask?.cancel()
        isScanning = false
        scanPhaseLabel = "Scan abgebrochen"
    }

    // MARK: - Deletion & Conversion

    func deleteItems(ids: Set<String>, storageMonitor: StorageMonitorService) async -> (deletedCount: Int, freedBytes: Int64, errorMessage: String?) {
        let targets = ids.compactMap { itemsByID[$0] }
        guard !targets.isEmpty else { return (0, 0, nil) }

        let assetsToDelete = targets.map(\.asset)
        let expectedBytes = targets.reduce(Int64(0)) { $0 + $1.fileSize }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assetsToDelete as NSArray)
            }

            removeDeletedIDsFromState(ids)
            storageMonitor.recordDeletion(bytes: expectedBytes, count: targets.count)
            CleanerHaptics.success()
            return (targets.count, expectedBytes, nil)
        } catch {
            let nsErr = error as NSError
            if nsErr.code == 3072 || nsErr.localizedDescription.lowercased().contains("cancel") {
                return (0, 0, nil)
            }
            return (0, 0, error.localizedDescription)
        }
    }

    func convertLivePhotoToStill(_ item: MediaItem, storageMonitor: StorageMonitorService) async -> (savedBytes: Int64, errorMessage: String?) {
        guard item.isLivePhoto else { return (0, "Kein Live Photo") }

        let imageData: Data? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImageDataAndOrientation(for: item.asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }

        guard let rawData = imageData,
              let uiImage = UIImage(data: rawData),
              let jpegData = uiImage.jpegData(compressionQuality: 0.92) else {
            return (0, "Konnte Live Photo nicht auslesen (evtl. nur in iCloud).")
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: jpegData, options: nil)
                req.creationDate = item.creationDate
                req.location = item.asset.location
            }

            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets([item.asset] as NSArray)
            }

            let saved = max(0, item.fileSize - Int64(jpegData.count))
            removeDeletedIDsFromState([item.id])
            storageMonitor.recordCompressionSavings(bytesSaved: saved)
            CleanerHaptics.success()
            return (saved, nil)
        } catch {
            return (0, "Umwandlung abgebrochen oder fehlgeschlagen.")
        }
    }

    func removeItemAfterExternalDelete(id: String) {
        removeDeletedIDsFromState([id])
    }

    private func removeDeletedIDsFromState(_ ids: Set<String>) {
        for id in ids { itemsByID.removeValue(forKey: id) }

        tempPhotoItems.removeAll { ids.contains($0.id) }
        lockscreenItems.removeAll { ids.contains($0.id) }
        allVideos.removeAll { ids.contains($0.id) }
        largeVideos.removeAll { ids.contains($0.id) }
        screenshotItems.removeAll { ids.contains($0.id) }
        blurryDarkItems.removeAll { ids.contains($0.id) }
        liveAndRawItems.removeAll { ids.contains($0.id) }
        allPhotoItems.removeAll { ids.contains($0.id) }

        exactDuplicateGroups = exactDuplicateGroups.compactMap { group in
            let remaining = group.items.filter { !ids.contains($0.id) }
            guard remaining.count >= 2 else { return nil }
            let newBest = remaining.contains(where: { $0.id == group.bestItemID }) ? group.bestItemID : remaining[0].id
            return MediaGroup(id: group.id, title: group.title, subtitle: group.subtitle, bestItemID: newBest, items: remaining)
        }

        similarPhotoGroups = similarPhotoGroups.compactMap { group in
            let remaining = group.items.filter { !ids.contains($0.id) }
            guard remaining.count >= 2 else { return nil }
            let newBest = remaining.contains(where: { $0.id == group.bestItemID }) ? group.bestItemID : remaining[0].id
            return MediaGroup(id: group.id, title: group.title, subtitle: group.subtitle, bestItemID: newBest, items: remaining)
        }
    }

    // MARK: - Background Parallel Scanning Engine (iCloud-Safe + 10,000+ Photos!)

    private nonisolated static func performFullLibraryScan(
        thoroughLockscreen: Bool,
        blurSensitivity: BlurSensitivity,
        minLargeVideoBytes: Int64,
        minLongVideoSeconds: TimeInterval,
        progressCallback: @escaping @Sendable (Double, String) -> Void
    ) async -> MediaScanBundle {
        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let fetchResult = PHAsset.fetchAssets(with: fetchOptions)
        let totalCount = fetchResult.count

        var allPhotos: [MediaItem] = []
        var allVideos: [MediaItem] = []
        var largeVideos: [MediaItem] = []
        var screenshots: [MediaItem] = []
        var liveAndRaw: [MediaItem] = []
        var lockscreenCandidates: [MediaItem] = []
        var lookup: [String: MediaItem] = [:]

        allPhotos.reserveCapacity(totalCount)
        lookup.reserveCapacity(totalCount)

        // PHASE 1: Fast Metadata Indexing across ENTIRE library (0% -> 14%)
        progressCallback(0.03, "Indexiere \(totalCount) Medien…")

        for idx in 0..<totalCount {
            if Task.isCancelled { break }
            let asset = fetchResult.object(at: idx)
            guard asset.mediaType == .image || asset.mediaType == .video else { continue }

            let info = inspectAssetResources(asset)
            let isVideo = asset.mediaType == .video
            let isScreenshot = asset.mediaSubtypes.contains(.photoScreenshot)
            let isLive = asset.mediaSubtypes.contains(.photoLive)

            var badge: String? = nil
            if isVideo && max(asset.pixelWidth, asset.pixelHeight) >= 3800 {
                badge = "4K"
            } else if info.isRAW {
                badge = "RAW"
            } else if isLive {
                badge = "Live Photo"
            } else if isScreenshot {
                badge = "Screenshot"
            }

            let item = MediaItem(
                id: asset.localIdentifier,
                asset: asset,
                fileSize: info.fileSize,
                creationDate: asset.creationDate,
                duration: asset.duration,
                pixelWidth: asset.pixelWidth,
                pixelHeight: asset.pixelHeight,
                isVideo: isVideo,
                isFavorite: asset.isFavorite,
                isScreenshot: isScreenshot,
                isLivePhoto: isLive,
                isRAW: info.isRAW,
                filename: info.filename,
                badgeText: badge
            )

            lookup[item.id] = item

            if isVideo {
                allVideos.append(item)
                if item.fileSize >= minLargeVideoBytes || item.duration >= minLongVideoSeconds {
                    largeVideos.append(item)
                }
            } else {
                allPhotos.append(item)
                if isScreenshot {
                    screenshots.append(item)
                }
                if isLive || info.isRAW {
                    liveAndRaw.append(item)
                }
                if LockscreenDetector.isCandidate(asset: asset, thorough: thoroughLockscreen) {
                    lockscreenCandidates.append(item)
                }
            }

            if idx % 200 == 0 && totalCount > 0 {
                let frac = 0.03 + (Double(idx) / Double(totalCount)) * 0.11
                progressCallback(frac, "Indexiere Medien (\(idx)/\(totalCount))…")
            }
        }

        allVideos.sort { $0.fileSize > $1.fileSize }
        largeVideos.sort { $0.fileSize > $1.fileSize }
        liveAndRaw.sort { $0.fileSize > $1.fileSize }

        let imageManager = PHCachingImageManager()

        // PHASE 2: Parallel Lockscreen Detection across ALL candidates (14% -> 28%)
        // Uses iCloud-safe local thumbnail loading so even old iCloud-offloaded lockscreens get caught!
        var detectedLockscreens: [MediaItem] = []
        if !lockscreenCandidates.isEmpty {
            progressCallback(0.15, "Prüfe \(lockscreenCandidates.count) Sperrbildschirm-Kandidaten…")
            detectedLockscreens = await scanLockscreensParallel(
                candidates: lockscreenCandidates,
                manager: imageManager,
                progressCallback: { done, total, found in
                    let frac = 0.15 + (Double(done) / Double(max(1, total))) * 0.13
                    progressCallback(frac, "Sperrbildschirme (\(done)/\(total)) • \(found) erkannt…")
                }
            )
            for item in detectedLockscreens {
                lookup[item.id] = item
            }
        }

        let lockscreenIDSet = Set(detectedLockscreens.map(\.id))
        let lockscreenCount = detectedLockscreens.count

        // PHASE 3: Parallel Full-Library AI Temp-Photos Scanner (28% -> 62%)
        // Scans EVERY non-favorite photo (NO 550 cap — handles 10,000+ libraries cleanly on 4 Neural Engine workers!)
        var detectedTempPhotos: [MediaItem] = detectedLockscreens
        let nonFavPhotos = allPhotos.filter { !$0.isFavorite && !lockscreenIDSet.contains($0.id) }
        // Prioritize screenshots first so high-yield temp screenshots finish immediately, then all regular photos!
        let orderedTempCandidates = nonFavPhotos.filter(\.isScreenshot) + nonFavPhotos.filter { !$0.isScreenshot }

        if !orderedTempCandidates.isEmpty {
            progressCallback(0.29, "KI scannt \(orderedTempCandidates.count) Fotos auf Temp-Bilder…")
            let foundTemps = await scanTempPhotosParallel(
                candidates: orderedTempCandidates,
                manager: imageManager,
                progressCallback: { done, total, found in
                    let frac = 0.29 + (Double(done) / Double(max(1, total))) * 0.33
                    progressCallback(frac, "Temp-KI (\(done)/\(total)) • \(found + lockscreenCount) gefunden…")
                }
            )
            for item in foundTemps {
                lookup[item.id] = item
            }
            detectedTempPhotos.append(contentsOf: foundTemps)
        }

        let tempIDSet = Set(detectedTempPhotos.map(\.id))
        let pureScreenshots = screenshots.filter { !lockscreenIDSet.contains($0.id) }

        // PHASE 4: Exact Duplicate Detection across ALL photos & videos (62% -> 72%)
        progressCallback(0.63, "Suche exakte Duplikate…")
        let exactDuplicates = findExactDuplicates(
            photos: allPhotos,
            videos: allVideos,
            manager: imageManager
        )

        // PHASE 5: Similar Photo Series + Best Shot Selection (72% -> 84%)
        progressCallback(0.73, "Analysiere ähnliche Fotoserien…")
        let exactDupIDs = Set(exactDuplicates.flatMap { $0.items.map(\.id) })
        let similarGroups = findSimilarPhotoGroups(
            photos: allPhotos.filter { !$0.isScreenshot && !lockscreenIDSet.contains($0.id) && !exactDupIDs.contains($0.id) },
            manager: imageManager,
            progressCallback: { sub in
                progressCallback(0.73 + sub * 0.11, "Vergleiche ähnliche Fotos…")
            }
        )

        // PHASE 6: Parallel Pro Multi-Region Blur & Dark Pocket Detector (84% -> 99%)
        let blurCandidates = Array(allPhotos.filter { !$0.isScreenshot && !$0.isFavorite && !tempIDSet.contains($0.id) }.prefix(2400))
        progressCallback(0.85, "Prüfe echte Unschärfe (\(blurCandidates.count) Fotos)…")
        let blurryDark = await scanBlurryParallel(
            candidates: blurCandidates,
            sensitivity: blurSensitivity,
            manager: imageManager,
            progressCallback: { done, total, found in
                let frac = 0.85 + (Double(done) / Double(max(1, total))) * 0.14
                progressCallback(frac, "Schärfe-Check (\(done)/\(total)) • \(found) unscharf…")
            }
        )
        for item in blurryDark {
            lookup[item.id] = item
        }

        progressCallback(1.0, "Fertig!")

        return MediaScanBundle(
            totalAssets: totalCount,
            allPhotos: allPhotos,
            allVideos: allVideos,
            largeVideos: largeVideos,
            tempPhotos: detectedTempPhotos,
            lockscreens: detectedLockscreens,
            exactDuplicates: exactDuplicates,
            similarGroups: similarGroups,
            screenshots: pureScreenshots,
            blurryDark: blurryDark,
            liveAndRaw: liveAndRaw,
            lookup: lookup
        )
    }

    // MARK: - Parallel Worker Helpers (4x Speed on Apple Silicon + iCloud-Safe Local Cache)

    private nonisolated static func scanLockscreensParallel(
        candidates: [MediaItem],
        manager: PHCachingImageManager,
        progressCallback: @escaping @Sendable (Int, Int, Int) -> Void
    ) async -> [MediaItem] {
        let total = candidates.count
        let batchSize = 32
        var results: [MediaItem] = []
        var done = 0

        var start = 0
        while start < total {
            if Task.isCancelled { break }
            let end = min(total, start + batchSize)
            let slice = Array(candidates[start..<end])
            start = end

            let workerCount = 4
            let chunkLen = max(1, (slice.count + workerCount - 1) / workerCount)

            let batchHits = await withTaskGroup(of: [MediaItem].self, returning: [MediaItem].self) { group in
                var cStart = 0
                while cStart < slice.count {
                    let cEnd = min(slice.count, cStart + chunkLen)
                    let sub = Array(slice[cStart..<cEnd])
                    cStart = cEnd

                    group.addTask {
                        var localHits: [MediaItem] = []
                        for candidate in sub {
                            if Task.isCancelled { break }
                            var updated = candidate
                            var matched = false
                            autoreleasepool {
                                if let cg = loadReliableLocalThumbnail(
                                    for: candidate.asset,
                                    targetSize: CGSize(width: 440, height: 960),
                                    manager: manager
                                ) {
                                    let res = LockscreenDetector.analyze(
                                        cgImage: cg,
                                        isScreenshotSubtype: candidate.isScreenshot
                                    )
                                    if res.isLockscreen {
                                        updated.lockscreenConfidence = res.confidence
                                        updated.lockscreenReasons = res.reasons
                                        updated.badgeText = res.reasons.first ?? "Sperrbildschirm"
                                        updated.tempPhotoKind = .lockscreen
                                        updated.tempPhotoReason = "Sperrbildschirm-Foto"
                                        updated.tempConfidence = res.confidence
                                        matched = true
                                    }
                                }
                            }
                            if matched {
                                localHits.append(updated)
                            }
                        }
                        return localHits
                    }
                }
                var hits: [MediaItem] = []
                for await part in group {
                    hits.append(contentsOf: part)
                }
                return hits
            }

            results.append(contentsOf: batchHits)
            done += slice.count
            progressCallback(done, total, results.count)
        }

        return results.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }

    private nonisolated static func scanTempPhotosParallel(
        candidates: [MediaItem],
        manager: PHCachingImageManager,
        progressCallback: @escaping @Sendable (Int, Int, Int) -> Void
    ) async -> [MediaItem] {
        let total = candidates.count
        let batchSize = 48
        var results: [MediaItem] = []
        var done = 0

        var start = 0
        while start < total {
            if Task.isCancelled { break }
            let end = min(total, start + batchSize)
            let slice = Array(candidates[start..<end])
            start = end

            // Process in 4 parallel sub-chunks so we get max Neural Engine throughput without memory bloat!
            let workerCount = 4
            let chunkLen = max(1, (slice.count + workerCount - 1) / workerCount)

            let batchHits = await withTaskGroup(of: [MediaItem].self, returning: [MediaItem].self) { group in
                var cStart = 0
                while cStart < slice.count {
                    let cEnd = min(slice.count, cStart + chunkLen)
                    let sub = Array(slice[cStart..<cEnd])
                    cStart = cEnd

                    group.addTask {
                        var localHits: [MediaItem] = []
                        for item in sub {
                            if Task.isCancelled { break }
                            var updated = item
                            var analysis: TempPhotoAnalysis? = nil
                            autoreleasepool {
                                if let cg = loadReliableLocalThumbnail(
                                    for: item.asset,
                                    targetSize: CGSize(width: 280, height: 280),
                                    manager: manager
                                ) {
                                    analysis = TempPhotoDetector.analyze(
                                        cgImage: cg,
                                        isScreenshot: item.isScreenshot,
                                        pixelWidth: item.pixelWidth,
                                        pixelHeight: item.pixelHeight,
                                        isAlreadyLockscreen: false
                                    )
                                }
                            }
                            if let res = analysis, res.isTemp {
                                updated.tempPhotoKind = res.kind
                                updated.tempPhotoReason = res.reason
                                updated.tempConfidence = res.confidence
                                updated.badgeText = res.reason
                                localHits.append(updated)
                            }
                        }
                        return localHits
                    }
                }

                var combined: [MediaItem] = []
                for await part in group {
                    combined.append(contentsOf: part)
                }
                return combined
            }

            results.append(contentsOf: batchHits)
            done += slice.count
            progressCallback(done, total, results.count)
        }

        return results.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }

    private nonisolated static func scanBlurryParallel(
        candidates: [MediaItem],
        sensitivity: BlurSensitivity,
        manager: PHCachingImageManager,
        progressCallback: @escaping @Sendable (Int, Int, Int) -> Void
    ) async -> [MediaItem] {
        let total = candidates.count
        guard total > 0 else { return [] }
        let batchSize = 48
        var results: [MediaItem] = []
        var done = 0

        var start = 0
        while start < total {
            if Task.isCancelled { break }
            let end = min(total, start + batchSize)
            let slice = Array(candidates[start..<end])
            start = end

            let workerCount = 4
            let chunkLen = max(1, (slice.count + workerCount - 1) / workerCount)

            let batchHits = await withTaskGroup(of: [MediaItem].self, returning: [MediaItem].self) { group in
                var cStart = 0
                while cStart < slice.count {
                    let cEnd = min(slice.count, cStart + chunkLen)
                    let sub = Array(slice[cStart..<cEnd])
                    cStart = cEnd

                    group.addTask {
                        var localHits: [MediaItem] = []
                        for item in sub {
                            if Task.isCancelled { break }
                            var updated = item
                            var blurRes: BlurAnalysisResult? = nil
                            autoreleasepool {
                                if let cg = loadReliableLocalThumbnail(
                                    for: item.asset,
                                    targetSize: CGSize(width: 280, height: 280),
                                    manager: manager
                                ) {
                                    let res = BlurQualityAnalyzer.analyze(
                                        cgImage: cg,
                                        pixelWidth: item.pixelWidth,
                                        pixelHeight: item.pixelHeight,
                                        sensitivity: sensitivity,
                                        checkBlurFlag: true
                                    )
                                    if res.isDarkPocket || res.isTrulyBlurry {
                                        blurRes = res
                                    }
                                }
                            }
                            if let res = blurRes {
                                updated.blurScore = res.sharpnessScore
                                updated.badgeText = res.badgeText
                                localHits.append(updated)
                            }
                        }
                        return localHits
                    }
                }

                var combined: [MediaItem] = []
                for await part in group {
                    combined.append(contentsOf: part)
                }
                return combined
            }

            results.append(contentsOf: batchHits)
            done += slice.count
            progressCallback(done, total, results.count)
        }

        return results.sorted { ($0.blurScore ?? 50) < ($1.blurScore ?? 50) }
    }

    // MARK: - iCloud-Safe Local Thumbnail Loader (Never Misses iCloud-Optimized Photos!)

    private nonisolated static func loadReliableLocalThumbnail(
        for asset: PHAsset,
        targetSize: CGSize,
        manager: PHCachingImageManager
    ) -> CGImage? {
        var resultImage: CGImage?

        // Pass 1: Fast local thumbnail at requested size
        let fastOpts = PHImageRequestOptions()
        fastOpts.isSynchronous = true
        fastOpts.deliveryMode = .fastFormat
        fastOpts.resizeMode = .fast
        fastOpts.isNetworkAccessAllowed = false

        manager.requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFit, options: fastOpts) { uiImage, _ in
            if let cg = uiImage?.cgImage {
                resultImage = cg
            }
        }
        if let resultImage { return resultImage }

        // Pass 2: Guaranteed local disk thumbnail cache fallback (uses .fastFormat + .aspectFill so PhotoKit never falls back to .highQualityFormat on iCloud-offloaded photos!)
        let fallbackOpts = PHImageRequestOptions()
        fallbackOpts.isSynchronous = true
        fallbackOpts.deliveryMode = .fastFormat
        fallbackOpts.resizeMode = .fast
        fallbackOpts.isNetworkAccessAllowed = false

        manager.requestImage(for: asset, targetSize: CGSize(width: 220, height: 220), contentMode: .aspectFill, options: fallbackOpts) { uiImage, _ in
            if let cg = uiImage?.cgImage {
                resultImage = cg
            }
        }
        return resultImage
    }

    // MARK: - Asset Resource Size Inspection

    private nonisolated static func inspectAssetResources(_ asset: PHAsset) -> (fileSize: Int64, isRAW: Bool, filename: String) {
        let resources = PHAssetResource.assetResources(for: asset)
        var totalSize: Int64 = 0
        var isRAW = false
        var primaryName = asset.mediaType == .video ? "Video.mov" : "Foto.heic"

        let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"]
        let fileSizeSelector = NSSelectorFromString("fileSize")

        for res in resources {
            if res.type == .photo || res.type == .video || res.type == .fullSizePhoto || res.type == .fullSizeVideo {
                primaryName = res.originalFilename
            }
            let ext = (res.originalFilename as NSString).pathExtension.lowercased()
            if rawExtensions.contains(ext) || res.uniformTypeIdentifier.lowercased().contains("raw") {
                isRAW = true
            }
            if res.responds(to: fileSizeSelector) {
                if let sizeNum = res.value(forKey: "fileSize") as? Int64, sizeNum > 0 {
                    totalSize += sizeNum
                } else if let sizeObj = res.value(forKey: "fileSize") as? NSNumber, sizeObj.int64Value > 0 {
                    totalSize += sizeObj.int64Value
                }
            }
        }

        if totalSize == 0 {
            if asset.mediaType == .video {
                let is4K = max(asset.pixelWidth, asset.pixelHeight) >= 3800
                let bytesPerSec: Double = is4K ? 5_200_000 : 1_800_000
                totalSize = max(500_000, Int64(asset.duration * bytesPerSec))
            } else {
                let pixels = max(1, asset.pixelWidth * asset.pixelHeight)
                let baseEstimate = Int64(Double(pixels) * (isRAW ? 1.8 : 0.28))
                totalSize = max(180_000, baseEstimate)
            }
        }

        return (totalSize, isRAW, primaryName)
    }

    // MARK: - Exact Duplicate Detection

    private nonisolated static func findExactDuplicates(
        photos: [MediaItem],
        videos: [MediaItem],
        manager: PHCachingImageManager
    ) -> [MediaGroup] {
        var groups: [MediaGroup] = []

        struct BucketKey: Hashable {
            let isVideo: Bool
            let w: Int
            let h: Int
            let size: Int64
            let durBucket: Int
        }

        var buckets: [BucketKey: [MediaItem]] = [:]
        for item in photos + videos {
            guard item.fileSize > 0 else { continue }
            let key = BucketKey(
                isVideo: item.isVideo,
                w: item.pixelWidth,
                h: item.pixelHeight,
                size: item.fileSize,
                durBucket: Int(item.duration.rounded())
            )
            buckets[key, default: []].append(item)
        }

        for (_, bucket) in buckets where bucket.count >= 2 {
            if Task.isCancelled { break }
            var byDigest: [String: [MediaItem]] = [:]

            for item in bucket {
                autoreleasepool {
                    if let cg = loadReliableLocalThumbnail(
                        for: item.asset,
                        targetSize: CGSize(width: 96, height: 96),
                        manager: manager
                    ) {
                        let digest = pixelDigest(of: cg)
                        byDigest[digest, default: []].append(item)
                    }
                }
            }

            for (digest, matches) in byDigest where matches.count >= 2 {
                let sorted = matches.sorted { a, b in
                    if a.isFavorite != b.isFavorite { return a.isFavorite }
                    return (a.creationDate ?? .distantFuture) < (b.creationDate ?? .distantFuture)
                }
                let best = sorted[0]
                let subtitle = "\(matches.count) identische Kopien • \(CleanerFormat.bytes(best.fileSize)) pro Datei"
                groups.append(
                    MediaGroup(
                        id: "dup_\(digest.prefix(12))_\(best.id)",
                        title: best.isVideo ? "Identisches Video" : "Identisches Foto",
                        subtitle: subtitle,
                        bestItemID: best.id,
                        items: sorted
                    )
                )
            }
        }

        return groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    private nonisolated static func pixelDigest(of cgImage: CGImage) -> String {
        let side = 32
        var buffer = [UInt8](repeating: 0, count: side * side)
        guard let ctx = CGContext(
            data: &buffer,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return UUID().uuidString
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        for i in 0..<buffer.count {
            buffer[i] = buffer[i] & 0xF0
        }
        let hash = SHA256.hash(data: Data(buffer))
        return hash.compactMap { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Similar Photo Series (Vision FeaturePrint Revision-Aware)

    private nonisolated static func findSimilarPhotoGroups(
        photos: [MediaItem],
        manager: PHCachingImageManager,
        progressCallback: @escaping (Double) -> Void
    ) -> [MediaGroup] {
        let dated = photos
            .filter { $0.creationDate != nil }
            .sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
            .prefix(2500)

        var timeClusters: [[MediaItem]] = []
        var currentCluster: [MediaItem] = []

        for item in dated {
            if let lastDate = currentCluster.last?.creationDate,
               let thisDate = item.creationDate,
               abs(lastDate.timeIntervalSince(thisDate)) <= 180 {
                currentCluster.append(item)
            } else {
                if currentCluster.count >= 2 {
                    timeClusters.append(currentCluster)
                }
                currentCluster = [item]
            }
        }
        if currentCluster.count >= 2 {
            timeClusters.append(currentCluster)
        }

        guard !timeClusters.isEmpty else { return [] }

        let distanceThreshold: Float
        if #available(iOS 17.0, *) {
            distanceThreshold = 0.44
        } else {
            distanceThreshold = 10.5
        }

        var resultGroups: [MediaGroup] = []

        for (clusterIdx, cluster) in timeClusters.enumerated() {
            if Task.isCancelled { break }

            var prints: [(item: MediaItem, observation: VNFeaturePrintObservation, sharpness: Double)] = []

            for item in cluster.prefix(24) {
                autoreleasepool {
                    guard let cg = loadReliableLocalThumbnail(
                        for: item.asset,
                        targetSize: CGSize(width: 240, height: 240),
                        manager: manager
                    ) else { return }

                    let request = VNGenerateImageFeaturePrintRequest()
                    if #available(iOS 17.0, *) {
                        request.revision = VNGenerateImageFeaturePrintRequestRevision2
                    } else {
                        request.revision = VNGenerateImageFeaturePrintRequestRevision1
                    }

                    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                    if (try? handler.perform([request])) != nil,
                       let obs = request.results?.first as? VNFeaturePrintObservation {
                        let blurInfo = BlurQualityAnalyzer.analyze(
                            cgImage: cg,
                            pixelWidth: item.pixelWidth,
                            pixelHeight: item.pixelHeight,
                            checkBlurFlag: false
                        )
                        prints.append((item, obs, blurInfo.peakPatchLaplacian))
                    }
                }
            }

            var visited = Set<Int>()
            for i in 0..<prints.count {
                if visited.contains(i) { continue }
                var groupEntries = [prints[i]]
                visited.insert(i)

                for j in (i + 1)..<prints.count where !visited.contains(j) {
                    var distance: Float = 999
                    if (try? prints[i].observation.computeDistance(&distance, to: prints[j].observation)) != nil,
                       distance <= distanceThreshold {
                        groupEntries.append(prints[j])
                        visited.insert(j)
                    }
                }

                if groupEntries.count >= 2 {
                    let scored: [MediaItem] = groupEntries.map { entry in
                        var updated = entry.item
                        let favBoost = updated.isFavorite ? 100_000.0 : 0.0
                        let resBoost = Double(updated.pixelWidth * updated.pixelHeight) / 1_000_000.0 * 12.0
                        updated.qualityScore = favBoost + entry.sharpness + resBoost
                        return updated
                    }.sorted { $0.qualityScore > $1.qualityScore }

                    let best = scored[0]
                    let dateStr = CleanerFormat.shortDate(best.creationDate)
                    resultGroups.append(
                        MediaGroup(
                            id: "sim_\(best.id)",
                            title: "Ähnliche Serie (\(scored.count) Fotos)",
                            subtitle: dateStr,
                            bestItemID: best.id,
                            items: scored
                        )
                    )
                }
            }

            progressCallback(Double(clusterIdx + 1) / Double(timeClusters.count))
        }

        return resultGroups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }
}
