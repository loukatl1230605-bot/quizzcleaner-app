import Photos
import SwiftUI
import UIKit

/// Fast, memory-safe asynchronous PhotoKit thumbnail loader with automatic request cancellation.
struct AssetThumbnailView: View {
    let asset: PHAsset
    var targetSize: CGSize = CGSize(width: 260, height: 260)
    var contentMode: ContentMode = .fill

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage? = nil
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        ZStack {
            StudioColors.surfaceMuted

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Image(systemName: asset.mediaType == .video ? "film" : "photo")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundColor(StudioColors.inkTertiary.opacity(0.6))
            }
        }
        .clipped()
        .onAppear {
            loadThumbnail()
        }
        .onChange(of: asset.localIdentifier) { _ in
            cancelRequest()
            image = nil
            loadThumbnail()
        }
        .onDisappear {
            cancelRequest()
        }
    }

    private func loadThumbnail() {
        let scale = max(1.0, displayScale)
        let pixelSize = CGSize(
            width: targetSize.width * scale,
            height: targetSize.height * scale
        )
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        requestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: pixelSize,
            contentMode: contentMode == .fill ? .aspectFill : .aspectFit,
            options: options
        ) { result, _ in
            if let result {
                DispatchQueue.main.async {
                    self.image = result
                }
            }
        }
    }

    private func cancelRequest() {
        if requestID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}

/// Crisp circular selection indicator for photo grids.
struct SelectionCheckCircle: View {
    let isSelected: Bool
    var accent: Color = StudioColors.emerald

    var body: some View {
        ZStack {
            Circle()
                .fill(isSelected ? accent : Color.black.opacity(0.38))
                .frame(width: 24, height: 24)
            Circle()
                .strokeBorder(Color.white.opacity(0.92), lineWidth: 1.8)
                .frame(width: 24, height: 24)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
            }
        }
        .shadow(color: Color.black.opacity(0.22), radius: 4, y: 1)
    }
}

/// Friendly empty state when a category has zero issues.
struct CleanEmptyStateCard: View {
    let icon: String
    let title: String
    let subtitle: String
    var tint: Color = StudioColors.emerald
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        StudioCard(padding: 26) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.13))
                        .frame(width: 64, height: 64)
                    Image(systemName: icon)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundColor(tint)
                }

                Text(title)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(StudioColors.inkPrimary)
                    .multilineTextAlignment(.center)

                Text(subtitle)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(StudioColors.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(StudioPrimaryButtonStyle(tint: tint))
                        .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
