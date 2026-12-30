import AVKit
import Photos
import SwiftUI
import UIKit

/// Full-screen high-res photo & video preview sheet so users can always inspect items before deleting.
struct MediaDetailSheet: View {
    let item: MediaItem
    let isSelectedForDeletion: Bool
    let onToggleSelect: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var fullImage: UIImage? = nil
    @State private var player: AVPlayer? = nil
    @State private var isLoading: Bool = true
    @State private var zoomScale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Media stage
                    ZStack {
                        Color.black.opacity(0.94)

                        if item.isVideo {
                            if let player {
                                VideoPlayer(player: player)
                            } else if isLoading {
                                ProgressView("Video wird geladen…")
                                    .tint(.white)
                                    .foregroundColor(.white)
                            }
                        } else {
                            if let fullImage {
                                Image(uiImage: fullImage)
                                    .resizable()
                                    .scaledToFit()
                                    .scaleEffect(zoomScale)
                                    .gesture(
                                        MagnificationGesture()
                                            .onChanged { val in
                                                zoomScale = max(1.0, min(4.0, val))
                                            }
                                            .onEnded { _ in
                                                withAnimation(.spring()) {
                                                    if zoomScale < 1.15 { zoomScale = 1.0 }
                                                }
                                            }
                                    )
                            } else {
                                ProgressView()
                                    .tint(.white)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                    // Clean Metadata & Action Footer
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            metadataPill(icon: "internaldrive", text: CleanerFormat.bytes(item.fileSize), tint: StudioColors.emerald)
                            metadataPill(icon: "aspectratio", text: item.resolutionLabel, tint: StudioColors.sky)
                            if item.isVideo {
                                metadataPill(icon: "clock", text: CleanerFormat.duration(item.duration), tint: StudioColors.coral)
                            }
                            if item.isFavorite {
                                metadataPill(icon: "heart.fill", text: "Favorit", tint: StudioColors.rose)
                            }
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.filename)
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundColor(StudioColors.inkPrimary)
                                    .lineLimit(1)
                                Text(CleanerFormat.shortDate(item.creationDate))
                                    .font(.system(size: 12.5))
                                    .foregroundColor(StudioColors.inkSecondary)
                            }
                            Spacer()
                        }

                        if !item.lockscreenReasons.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.iphone")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(StudioColors.indigo)
                                Text("Sperrbildschirm (\(item.lockscreenConfidence) %): " + item.lockscreenReasons.joined(separator: " • "))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(StudioColors.indigo)
                                    .lineLimit(2)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(StudioColors.indigo.opacity(0.11))
                            )
                        } else if let tempReason = item.tempPhotoReason {
                            HStack(spacing: 6) {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(StudioColors.teal)
                                Text("Temp-Foto KI (\(item.tempConfidence) %): \(tempReason)")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(StudioColors.teal)
                                    .lineLimit(2)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(StudioColors.teal.opacity(0.11))
                            )
                        } else if let blurScore = item.blurScore {
                            HStack(spacing: 6) {
                                Image(systemName: "eye.slash")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(StudioColors.rose)
                                Text("Gemessene Bildschärfe: \(blurScore) / 100")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(StudioColors.rose)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(StudioColors.rose.opacity(0.11))
                            )
                        }

                        Button {
                            CleanerHaptics.selection()
                            onToggleSelect()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isSelectedForDeletion ? "checkmark.circle.fill" : "trash")
                                Text(isSelectedForDeletion ? "Zum Löschen vorgemerkt (Tippen zum Behalten)" : "Zum Löschen markieren")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(StudioPrimaryButtonStyle(tint: isSelectedForDeletion ? StudioColors.rose : StudioColors.emerald))
                    }
                    .padding(16)
                    .background(StudioColors.surface)
                }
            }
            .navigationTitle(item.isVideo ? "Video-Vorschau" : "Foto-Vorschau")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Fertig") {
                        player?.pause()
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
        }
        .onAppear {
            loadFullMedia()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func metadataPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundColor(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(tint.opacity(0.12))
        )
    }

    private func loadFullMedia() {
        if item.isVideo {
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.deliveryMode = .automatic
            PHImageManager.default().requestPlayerItem(forVideo: item.asset, options: opts) { playerItem, _ in
                DispatchQueue.main.async {
                    self.isLoading = false
                    if let playerItem {
                        let p = AVPlayer(playerItem: playerItem)
                        self.player = p
                        p.play()
                    }
                }
            }
        } else {
            let opts = PHImageRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.deliveryMode = .highQualityFormat
            PHImageManager.default().requestImage(
                for: item.asset,
                targetSize: CGSize(width: 1400, height: 1400),
                contentMode: .aspectFit,
                options: opts
            ) { img, _ in
                DispatchQueue.main.async {
                    self.isLoading = false
                    if let img { self.fullImage = img }
                }
            }
        }
    }
}
