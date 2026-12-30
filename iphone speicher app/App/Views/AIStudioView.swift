import PhotosUI
import SwiftUI
import UIKit

enum AIStudioMode: String, CaseIterable, Identifiable {
    case photoOpinion = "KI-Meinung"
    case photoEditor = "Foto-Studio"

    var id: String { rawValue }
}

/// Dedicated KI-Studio Tab:
/// 1. KI-Meinung: Pick 1–10 photos -> On-Device Vision AI Jury ranks #1..#N with clear German verdicts & tips!
/// 2. Foto-Studio: Jump directly with any photo into Smart Object Remover, Face Twirl/Blur/Pixel & Custom Color Studio!
struct AIStudioView: View {
    let onToast: (String, String, Color) -> Void

    @State private var mode: AIStudioMode = .photoOpinion
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var rankedResults: [PhotoRankResult] = []
    @State private var isAnalyzing: Bool = false
    @State private var editorImage: UIImage? = nil

    var body: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                VStack(spacing: 12) {
                    // Clean Mode Segmented Picker
                    Picker("Modus", selection: $mode) {
                        ForEach(AIStudioMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                    if mode == .photoOpinion {
                        opinionScrollBody
                    } else {
                        PhotoEditorView(sourceImage: $editorImage, onToast: onToast)
                    }
                }
            }
            .navigationTitle("KI-Studio")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: pickerItems) { newItems in
                guard !newItems.isEmpty else { return }
                analyzeSelectedPhotos(newItems)
            }
        }
    }

    // MARK: - KI-Meinung (Photo Jury & Ranker)

    private var opinionScrollBody: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                // Hero Callout Card
                StudioCard(padding: 18, cornerRadius: 22) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            CategoryIconBadge(systemName: "sparkles", tint: StudioColors.indigo, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("KI-Meinung einholen")
                                    .font(.system(size: 17, weight: .bold, design: .rounded))
                                    .foregroundColor(StudioColors.inkPrimary)
                                Text("Wähle z. B. 5 Bilder — die KI kürt das beste!")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(StudioColors.inkSecondary)
                            }
                            Spacer()
                        }

                        Text("Bewertet komplett lokal auf deinem iPhone nach Schärfe, Gesichts-Qualität, Belichtung, Bildkomposition (Drittel-Regel) & Farbharmonie.")
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkSecondary)

                        PhotosPicker(
                            selection: $pickerItems,
                            maxSelectionCount: 10,
                            matching: .images
                        ) {
                            HStack(spacing: 8) {
                                Image(systemName: "photo.stack.fill")
                                Text(rankedResults.isEmpty ? "1–10 Fotos zum Bewerten wählen" : "Neue Fotos vergleichen")
                            }
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 13)
                            .background(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(StudioColors.indigo)
                            )
                            .shadow(color: StudioColors.indigo.opacity(0.26), radius: 10, x: 0, y: 5)
                        }
                    }
                }

                if isAnalyzing {
                    StudioCard(padding: 26) {
                        VStack(spacing: 14) {
                            ProgressView()
                                .scaleEffect(1.2)
                                .tint(StudioColors.indigo)
                            Text("KI-Jury prüft Fokus, Licht, Gesicht & Komposition…")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else if !rankedResults.isEmpty {
                    ForEach(Array(rankedResults.enumerated()), id: \.element.id) { index, result in
                        rankedPhotoCard(rank: index + 1, result: result)
                    }
                } else {
                    // Quick Shortcut Card to jump directly into Editor
                    StudioCard(padding: 16, cornerRadius: 20) {
                        HStack(spacing: 12) {
                            CategoryIconBadge(systemName: "wand.and.stars", tint: StudioColors.emerald, size: 42)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Oder direkt im Foto-Studio loslegen")
                                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                    .foregroundColor(StudioColors.inkPrimary)
                                Text("Gesichter mit Wirbel/Blur/Pixel verdecken, Objekte smart entfernen & eigene Farb-Filter speichern.")
                                    .font(.system(size: 12))
                                    .foregroundColor(StudioColors.inkSecondary)
                            }
                            Spacer()
                            Button("Öffnen") {
                                CleanerHaptics.light()
                                mode = .photoEditor
                            }
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(StudioColors.emerald))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
    }

    private func rankedPhotoCard(rank: Int, result: PhotoRankResult) -> some View {
        let isWinner = (rank == 1)
        let accent = isWinner ? StudioColors.emerald : StudioColors.indigo

        return StudioCard(padding: 14, cornerRadius: 22) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text(isWinner ? "🏆 #1 Testsieger" : "#\(rank)")
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(accent))

                    Spacer()

                    Text("\(result.totalScore) / 100 Punkte")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(accent)
                }

                // Photo Preview
                Image(uiImage: result.image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: isWinner ? 240 : 180)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                // German AI Verdict
                Text(result.verdict)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundColor(StudioColors.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                // Breakdown Score Bars
                VStack(spacing: 6) {
                    scoreBar(label: "Schärfe", score: result.sharpnessScore, color: StudioColors.emerald)
                    scoreBar(label: "Belichtung", score: result.lightingScore, color: StudioColors.ochre)
                    scoreBar(label: "Komposition", score: result.compositionScore, color: StudioColors.sky)
                    scoreBar(label: "Farben", score: result.colorScore, color: StudioColors.coral)
                    if let face = result.faceScore {
                        scoreBar(label: "Gesicht", score: face, color: StudioColors.indigo)
                    }
                }

                if !result.tips.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "lightbulb.fill")
                            .font(.system(size: 11))
                            .foregroundColor(StudioColors.ochre)
                        Text("Tipp: " + result.tips.joined(separator: " • "))
                            .font(.system(size: 12))
                            .foregroundColor(StudioColors.inkSecondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(StudioColors.ochre.opacity(0.10)))
                }

                // Direct 1-Tap Bridge to Photo Studio!
                Button {
                    CleanerHaptics.medium()
                    editorImage = result.image
                    withAnimation {
                        mode = .photoEditor
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "wand.and.stars")
                        Text("Im Foto-Studio bearbeiten (Gesicht / Filter / Entfernen)")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(StudioSecondaryButtonStyle())
            }
        }
    }

    private func scoreBar(label: String, score: Int, color: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(StudioColors.inkSecondary)
                .frame(width: 82, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(StudioColors.surfaceMuted)
                    Capsule()
                        .fill(color)
                        .frame(width: max(6, geo.size.width * CGFloat(score) / 100.0))
                }
            }
            .frame(height: 7)

            Text("\(score)")
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(StudioColors.inkPrimary)
                .frame(width: 26, alignment: .trailing)
        }
    }

    private func analyzeSelectedPhotos(_ items: [PhotosPickerItem]) {
        isAnalyzing = true
        rankedResults = []

        Task {
            var loadedImages: [UIImage] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    loadedImages.append(img)
                }
            }

            let results = await PhotoRankerService.rank(images: loadedImages)
            await MainActor.run {
                rankedResults = results
                isAnalyzing = false
                pickerItems = []
                if !results.isEmpty {
                    CleanerHaptics.success()
                }
            }
        }
    }
}
