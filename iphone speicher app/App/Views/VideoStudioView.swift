import SwiftUI

/// Dedicated Big & Long Video Cleaner + Built-in On-Device Video Compressor.
struct VideoStudioView: View {
    @ObservedObject var scanner: MediaScannerService
    @ObservedObject var storageMonitor: StorageMonitorService
    @ObservedObject var settings: CleanerSettings
    @Binding var selectedIDs: Set<String>
    let onInspect: (MediaItem) -> Void
    let onToast: (String, String, Color) -> Void

    @State private var filterMode: VideoFilterMode = .all
    @State private var sortMode: VideoSortMode = .largest
    @State private var videoToCompress: MediaItem? = nil

    private var filteredVideos: [MediaItem] {
        let base = scanner.allVideos
        let filtered: [MediaItem]
        switch filterMode {
        case .all:
            filtered = base
        case .overFiveMin:
            filtered = base.filter { $0.duration >= 300 }
        case .overThreeMin:
            filtered = base.filter { $0.duration >= 180 }
        case .over100MB:
            filtered = base.filter { $0.fileSize >= 100_000_000 }
        case .fourK:
            filtered = base.filter { $0.is4KVideo }
        }

        switch sortMode {
        case .largest:
            return filtered.sorted { $0.fileSize > $1.fileSize }
        case .longest:
            return filtered.sorted { $0.duration > $1.duration }
        case .oldest:
            return filtered.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        case .newest:
            return filtered.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            // Filter & Sort Header
            VStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(VideoFilterMode.allCases) { mode in
                            let active = filterMode == mode
                            Button {
                                CleanerHaptics.selection()
                                filterMode = mode
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .foregroundColor(active ? .white : StudioColors.inkSecondary)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 8)
                                    .background(
                                        Capsule().fill(active ? StudioColors.coral : StudioColors.surface)
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(active ? Color.clear : StudioColors.hairline, lineWidth: 1)
                                    )
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }

                HStack {
                    let sumBytes = filteredVideos.reduce(Int64(0)) { $0 + $1.fileSize }
                    Text("\(filteredVideos.count) Videos • \(CleanerFormat.bytes(sumBytes))")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundColor(StudioColors.inkSecondary)
                        .monospacedDigit()

                    Spacer()

                    Menu {
                        ForEach(VideoSortMode.allCases) { mode in
                            Button {
                                sortMode = mode
                            } label: {
                                Label(mode.rawValue, systemImage: sortMode == mode ? "checkmark" : "arrow.up.arrow.down")
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 11, weight: .bold))
                            Text("Sortieren: \(sortMode.rawValue)")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundColor(StudioColors.inkPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(StudioColors.surfaceMuted))
                    }
                }
                .padding(.horizontal, 16)
            }

            if filteredVideos.isEmpty {
                CleanEmptyStateCard(
                    icon: "film.stack",
                    title: "Keine Videos in diesem Filter",
                    subtitle: filterMode == .all
                        ? "Deine Mediathek enthält aktuell keine Videos."
                        : "Es wurden keine Videos für „\(filterMode.rawValue)“ gefunden. Wechsle oben den Filter.",
                    tint: StudioColors.coral
                )
                .padding(.horizontal, 16)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(filteredVideos) { video in
                        videoRowCard(video)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .sheet(item: $videoToCompress) { item in
            VideoCompressionSheet(
                item: item,
                scanner: scanner,
                storageMonitor: storageMonitor,
                onComplete: { msg in
                    onToast("checkmark.circle.fill", msg, StudioColors.emerald)
                }
            )
        }
    }

    private func videoRowCard(_ video: MediaItem) -> some View {
        let isSelected = selectedIDs.contains(video.id)

        return StudioCard(padding: 12, cornerRadius: 18) {
            HStack(spacing: 12) {
                // Video Thumbnail with Duration Pill
                Button {
                    onInspect(video)
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        AssetThumbnailView(asset: video.asset, targetSize: CGSize(width: 180, height: 180))
                            .frame(width: 82, height: 82)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))

                        Text(CleanerFormat.duration(video.duration))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.68)))
                            .padding(5)

                        if video.isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Circle().fill(StudioColors.rose))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(5)
                        }
                    }
                }
                .buttonStyle(.plain)

                // Info & Compress Button
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(CleanerFormat.bytes(video.fileSize))
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(StudioColors.inkPrimary)

                        if video.is4KVideo {
                            Text("4K")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.coral)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(StudioColors.coral.opacity(0.14)))
                        }
                        if video.duration >= 300 {
                            Text("≥ 5 Min")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.ochre)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(StudioColors.ochre.opacity(0.14)))
                        }
                    }

                    Text("\(CleanerFormat.shortDate(video.creationDate)) • \(video.pixelWidth)×\(video.pixelHeight)")
                        .font(.system(size: 12))
                        .foregroundColor(StudioColors.inkSecondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        Button {
                            CleanerHaptics.light()
                            videoToCompress = video
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 11, weight: .bold))
                                Text("Komprimieren")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(StudioColors.emerald)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(StudioColors.emerald.opacity(0.12))
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            onInspect(video)
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(StudioColors.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(StudioColors.surfaceMuted))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 4)

                // Delete Selection Toggle
                Button {
                    CleanerHaptics.selection()
                    if isSelected {
                        selectedIDs.remove(video.id)
                    } else {
                        selectedIDs.insert(video.id)
                    }
                } label: {
                    SelectionCheckCircle(isSelected: isSelected, accent: StudioColors.rose)
                        .padding(4)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Video Compression Modal Sheet

struct VideoCompressionSheet: View {
    let item: MediaItem
    @ObservedObject var scanner: MediaScannerService
    @ObservedObject var storageMonitor: StorageMonitorService
    let onComplete: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var compressor = VideoCompressorService()
    @State private var selectedPreset: VideoCompressionPreset = .balanced1080p
    @State private var isSaving: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Video Summary Card
                        StudioCard {
                            HStack(spacing: 14) {
                                AssetThumbnailView(asset: item.asset, targetSize: CGSize(width: 160, height: 160))
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Originalvideo")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(StudioColors.inkSecondary)
                                    Text(CleanerFormat.bytes(item.fileSize))
                                        .font(.system(size: 22, weight: .bold, design: .rounded))
                                        .foregroundColor(StudioColors.inkPrimary)
                                        .monospacedDigit()
                                    Text("Länge: \(CleanerFormat.duration(item.duration)) • \(item.resolutionLabel)")
                                        .font(.system(size: 12.5))
                                        .foregroundColor(StudioColors.inkSecondary)
                                }
                                Spacer()
                            }
                        }

                        if let result = compressor.latestResult {
                            // Result Before -> After Card
                            StudioCard {
                                VStack(spacing: 16) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text("Vorher")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundColor(StudioColors.inkSecondary)
                                            Text(CleanerFormat.bytes(result.originalBytes))
                                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                                .foregroundColor(StudioColors.inkSecondary)
                                                .strikethrough()
                                        }

                                        Spacer()
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundColor(StudioColors.emerald)
                                        Spacer()

                                        VStack(alignment: .trailing, spacing: 3) {
                                            Text("Neu")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundColor(StudioColors.emerald)
                                            Text(CleanerFormat.bytes(result.compressedBytes))
                                                .font(.system(size: 22, weight: .bold, design: .rounded))
                                                .foregroundColor(StudioColors.emerald)
                                        }
                                    }

                                    HStack(spacing: 8) {
                                        Image(systemName: "sparkles")
                                            .foregroundColor(StudioColors.emerald)
                                        Text("\(CleanerFormat.bytes(result.savedBytes)) gespart (\(result.savedPercent) % kleiner!)")
                                            .font(.system(size: 14, weight: .bold, design: .rounded))
                                            .foregroundColor(StudioColors.emerald)
                                    }
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(StudioColors.emerald.opacity(0.12))
                                    )

                                    VStack(spacing: 10) {
                                        Button {
                                            Task {
                                                isSaving = true
                                                let outcome = await compressor.saveCompressed(
                                                    originalItem: item,
                                                    deleteOriginal: true,
                                                    scanner: scanner,
                                                    storageMonitor: storageMonitor
                                                )
                                                isSaving = false
                                                onComplete(outcome.message)
                                                dismiss()
                                            }
                                        } label: {
                                            HStack {
                                                if isSaving { ProgressView().tint(.white) }
                                                Text("Original ersetzen (empfohlen)")
                                            }
                                            .frame(maxWidth: .infinity)
                                        }
                                        .buttonStyle(StudioPrimaryButtonStyle(tint: StudioColors.emerald))
                                        .disabled(isSaving)

                                        Button {
                                            Task {
                                                isSaving = true
                                                let outcome = await compressor.saveCompressed(
                                                    originalItem: item,
                                                    deleteOriginal: false,
                                                    scanner: scanner,
                                                    storageMonitor: storageMonitor
                                                )
                                                isSaving = false
                                                onComplete(outcome.message)
                                                dismiss()
                                            }
                                        } label: {
                                            Text("Komprimierte Kopie speichern & Original behalten")
                                                .frame(maxWidth: .infinity)
                                        }
                                        .buttonStyle(StudioSecondaryButtonStyle())
                                        .disabled(isSaving)
                                    }
                                }
                            }
                        } else if compressor.isCompressing {
                            // Live Compression Progress Card
                            StudioCard(padding: 22) {
                                VStack(spacing: 16) {
                                    Text("\(Int((compressor.progress * 100).rounded())) %")
                                        .font(.system(size: 34, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundColor(StudioColors.emerald)

                                    ProgressView(value: compressor.progress)
                                        .tint(StudioColors.emerald)

                                    Text(compressor.statusLabel)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundColor(StudioColors.inkSecondary)

                                    Button("Abbrechen") {
                                        compressor.cancel()
                                    }
                                    .buttonStyle(StudioSecondaryButtonStyle())
                                }
                            }
                        } else {
                            // Preset Picker
                            StudioCard {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Qualitätsstufe wählen")
                                        .font(.system(size: 15, weight: .bold, design: .rounded))
                                        .foregroundColor(StudioColors.inkPrimary)

                                    ForEach(VideoCompressionPreset.allCases) { preset in
                                        let active = selectedPreset == preset
                                        Button {
                                            CleanerHaptics.selection()
                                            selectedPreset = preset
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: active ? "largecircle.fill.circle" : "circle")
                                                    .font(.system(size: 19, weight: .semibold))
                                                    .foregroundColor(active ? StudioColors.emerald : StudioColors.inkTertiary)

                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(preset.title)
                                                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                                                        .foregroundColor(StudioColors.inkPrimary)
                                                    Text(preset.detail)
                                                        .font(.system(size: 12.5))
                                                        .foregroundColor(StudioColors.inkSecondary)
                                                }
                                                Spacer()
                                            }
                                            .padding(12)
                                            .background(
                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .fill(active ? StudioColors.emerald.opacity(0.09) : StudioColors.surfaceMuted.opacity(0.65))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .strokeBorder(active ? StudioColors.emerald.opacity(0.45) : Color.clear, lineWidth: 1.2)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    if let err = compressor.errorMessage {
                                        Text(err)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundColor(StudioColors.rose)
                                            .padding(.top, 4)
                                    }

                                    Button {
                                        CleanerHaptics.medium()
                                        Task {
                                            await compressor.compress(item: item, preset: selectedPreset)
                                        }
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                            Text("Jetzt lokal komprimieren")
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(StudioPrimaryButtonStyle(tint: StudioColors.emerald))
                                    .padding(.top, 6)
                                }
                            }
                        }

                        Text("Aufnahmedatum & Standort bleiben beim Komprimieren automatisch erhalten.")
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkTertiary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Video-Komprimierer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Schließen") {
                        compressor.reset()
                        dismiss()
                    }
                }
            }
        }
        .onDisappear {
            compressor.reset()
        }
    }
}
