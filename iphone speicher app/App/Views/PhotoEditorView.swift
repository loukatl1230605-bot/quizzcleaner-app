import PhotosUI
import SwiftUI
import UIKit

enum StudioEditorTool: String, CaseIterable, Identifiable {
    case smartErase = "Smart Entfernen"
    case faceShield = "Gesicht"
    case filtersColors = "Filter & Farben"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .smartErase: return "wand.and.stars"
        case .faceShield: return "face.dashed"
        case .filtersColors: return "slider.horizontal.3"
        }
    }
}

enum EraseInputMode: String, CaseIterable, Identifiable {
    case smartTap = "Antippen (KI)"
    case brush = "Pinsel"

    var id: String { rawValue }
}

/// Interactive Full-Featured Photo Studio:
/// 1. Smart Object Removal (Tap AI Subject Cutout + Brush + Multi-Scale PatchMatch Fill)
/// 2. Automatic Face Detection & Anonymization (Twirl / Blur / Pixel + Manual Spots)
/// 3. Filter Presets (B&W, Noir, Film, Cool, Vivid...) + 9 Custom Color Grading Sliders + Save to Gallery
struct PhotoEditorView: View {
    @Binding var sourceImage: UIImage?
    let onToast: (String, String, Color) -> Void

    @State private var activeTool: StudioEditorTool = .smartErase
    @State private var pickerItem: PhotosPickerItem? = nil

    // Base image history (for Smart Erase multi-step undo)
    @State private var originalImage: UIImage? = nil
    @State private var workingImage: UIImage? = nil
    @State private var imageUndoStack: [UIImage] = []
    @State private var renderedPreview: UIImage? = nil

    // Smart Object Removal State
    @State private var eraseInputMode: EraseInputMode = .smartTap
    @State private var brushStrokes: [MaskBrushStroke] = []
    @State private var activeStroke: MaskBrushStroke? = nil
    @State private var autoMasks: [DetectedObjectMask] = []
    @State private var brushSize: Double = 0.075 // Normalized 0.025...0.18
    @State private var isDetectingObject: Bool = false
    @State private var isRemovingObject: Bool = false

    // Face Anonymization State
    @State private var faceTargets: [FaceMaskTarget] = []
    @State private var isDetectingFaces: Bool = false
    @State private var faceStyle: FaceAnonymizeStyle = .twirl
    @State private var faceIntensity: Double = 0.95
    @State private var faceScale: Double = 1.05
    @State private var manualFaceTapMode: Bool = false

    // Filter & Custom Color State
    @State private var filterPreset: EditorFilterPreset = .original
    @State private var adjustments: ColorAdjustments = ColorAdjustments()
    @State private var showColorSliders: Bool = false

    // Compare & Export State
    @State private var isComparingOriginal: Bool = false
    @State private var isSaving: Bool = false
    @State private var renderTask: Task<Void, Never>? = nil

    private var hasAnyMask: Bool {
        !brushStrokes.isEmpty || !autoMasks.isEmpty || activeStroke != nil
    }

    var body: some View {
        VStack(spacing: 12) {
            if let displayImg = (isComparingOriginal ? originalImage : (renderedPreview ?? workingImage)) {
                // Top Action Bar (Change Photo / Compare / Undo / Save)
                editorTopActions

                // Interactive Image Stage
                imageCanvasStage(displayImage: displayImg)
                    .frame(height: 360)
                    .padding(.horizontal, 16)

                // Tool-Specific Control Deck
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        // Tool Mode Segmented Switcher
                        toolModeBar

                        switch activeTool {
                        case .smartErase:
                            smartEraseControls
                        case .faceShield:
                            faceShieldControls
                        case .filtersColors:
                            filtersAndColorsControls
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                }
            } else {
                // Empty Picker State
                StudioCard(padding: 28) {
                    VStack(spacing: 16) {
                        ZStack {
                            Circle()
                                .fill(StudioColors.emerald.opacity(0.13))
                                .frame(width: 72, height: 72)
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 32, weight: .semibold))
                                .foregroundColor(StudioColors.emerald)
                        }

                        Text("Quizz Foto-Studio")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)

                        Text("Entferne störende Objekte smart aus dem Bild, mache Gesichter per Wirbel/Blur/Pixel unkenntlich oder erstelle eigene Farb- & Schwarz-Weiß-Looks.")
                            .font(.system(size: 13.5))
                            .foregroundColor(StudioColors.inkSecondary)
                            .multilineTextAlignment(.center)

                        PhotosPicker(selection: $pickerItem, matching: .images) {
                            HStack(spacing: 8) {
                                Image(systemName: "photo.on.rectangle.angled")
                                Text("Foto aus Galerie wählen")
                            }
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 13)
                            .background(
                                RoundedRectangle(cornerRadius: 15, style: .continuous)
                                    .fill(StudioColors.emerald)
                            )
                            .shadow(color: StudioColors.emerald.opacity(0.26), radius: 10, x: 0, y: 5)
                        }
                    }
                }
                .padding(16)
            }
        }
        .onAppear {
            if let incoming = sourceImage, originalImage == nil {
                loadNewImage(incoming)
            }
        }
        .onChange(of: sourceImage) { newImg in
            if let newImg {
                loadNewImage(newImg)
            }
        }
        .onChange(of: pickerItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let uiImg = UIImage(data: data) {
                    await MainActor.run {
                        sourceImage = uiImg
                        loadNewImage(uiImg)
                    }
                }
            }
        }
    }

    // MARK: - Top Bar

    private var editorTopActions: some View {
        HStack(spacing: 8) {
            PhotosPicker(selection: $pickerItem, matching: .images) {
                HStack(spacing: 5) {
                    Image(systemName: "photo")
                        .font(.system(size: 12.5, weight: .bold))
                    Text("Foto")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                .foregroundColor(StudioColors.inkPrimary)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Capsule().fill(StudioColors.surface))
                .overlay(Capsule().strokeBorder(StudioColors.hairline, lineWidth: 1))
            }

            if !imageUndoStack.isEmpty {
                Button {
                    CleanerHaptics.selection()
                    if let prev = imageUndoStack.popLast() {
                        workingImage = prev
                        brushStrokes.removeAll()
                        autoMasks.removeAll()
                        schedulePreviewRender()
                    }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(StudioColors.inkPrimary)
                        .padding(9)
                        .background(Circle().fill(StudioColors.surface))
                        .overlay(Circle().strokeBorder(StudioColors.hairline, lineWidth: 1))
                }
            }

            Spacer()

            // Press-and-hold Before/After Compare Button
            Text(isComparingOriginal ? "Original" : "Vorher")
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundColor(isComparingOriginal ? .white : StudioColors.inkPrimary)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Capsule().fill(isComparingOriginal ? StudioColors.indigo : StudioColors.surface))
                .overlay(Capsule().strokeBorder(StudioColors.hairline, lineWidth: 1))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in isComparingOriginal = true }
                        .onEnded { _ in isComparingOriginal = false }
                )

            Button {
                saveFinalImageToGallery()
            } label: {
                HStack(spacing: 5) {
                    if isSaving {
                        ProgressView().tint(.white).scaleEffect(0.75)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 12.5, weight: .bold))
                    }
                    Text("Speichern")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(Capsule().fill(StudioColors.emerald))
            }
            .disabled(isSaving || isRemovingObject)
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Interactive Photo Canvas

    private func imageCanvasStage(displayImage: UIImage) -> some View {
        GeometryReader { geo in
            let fittedRect = aspectFitRect(imageSize: displayImage.size, in: geo.size)

            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.black.opacity(0.92))

                Image(uiImage: displayImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: fittedRect.width, height: fittedRect.height)
                    .position(x: fittedRect.midX, y: fittedRect.midY)

                // Overlay 1: Smart Erase Mask Visualization (Auto Masks + Brush Strokes)
                if activeTool == .smartErase && !isComparingOriginal {
                    maskOverlayCanvas(fittedRect: fittedRect)
                }

                // Overlay 2: Tappable Face Boxes in Face Shield Mode
                if activeTool == .faceShield && !isComparingOriginal {
                    ForEach($faceTargets) { $target in
                        let rx = fittedRect.minX + target.normalizedRect.minX * fittedRect.width
                        let ry = fittedRect.minY + target.normalizedRect.minY * fittedRect.height
                        let rw = target.normalizedRect.width * fittedRect.width
                        let rh = target.normalizedRect.height * fittedRect.height

                        Ellipse()
                            .strokeBorder(
                                target.isEnabled ? StudioColors.emerald : Color.white.opacity(0.7),
                                style: StrokeStyle(lineWidth: target.isEnabled ? 2.4 : 1.5, dash: target.isEnabled ? [] : [5, 4])
                            )
                            .background(
                                Ellipse().fill(target.isEnabled ? StudioColors.emerald.opacity(0.10) : Color.clear)
                            )
                            .frame(width: max(28, rw), height: max(28, rh))
                            .position(x: rx + rw * 0.5, y: ry + rh * 0.5)
                            .onTapGesture {
                                CleanerHaptics.selection()
                                target.isEnabled.toggle()
                                schedulePreviewRender()
                            }
                    }
                }

                // Loading Indicator Overlay (Smart Detection or PatchMatch Removal)
                if isRemovingObject || isDetectingObject {
                    ZStack {
                        Color.black.opacity(0.45)
                        VStack(spacing: 10) {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.2)
                            Text(isRemovingObject ? "Entferne Objekt & rekonstruiere Hintergrund…" : "Erkenne Objekt-Umriss…")
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.78)))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        handleCanvasDragChanged(location: value.location, fittedRect: fittedRect)
                    }
                    .onEnded { value in
                        handleCanvasDragEnded(location: value.location, translation: value.translation, fittedRect: fittedRect)
                    }
            )
        }
    }

    private func maskOverlayCanvas(fittedRect: CGRect) -> some View {
        Canvas { ctx, _ in
            // 1. Draw auto-detected object masks
            for am in autoMasks {
                let cellW = fittedRect.width / CGFloat(am.width)
                let cellH = fittedRect.height / CGFloat(am.height)
                let step = max(1, am.width / 110)
                for y in stride(from: 0, to: am.height, by: step) {
                    for x in stride(from: 0, to: am.width, by: step) {
                        if am.bytes[y * am.width + x] > 127 {
                            let r = CGRect(
                                x: fittedRect.minX + CGFloat(x) * cellW,
                                y: fittedRect.minY + CGFloat(y) * cellH,
                                width: cellW * CGFloat(step) + 0.6,
                                height: cellH * CGFloat(step) + 0.6
                            )
                            ctx.fill(Path(r), with: .color(StudioColors.rose.opacity(0.46)))
                        }
                    }
                }
            }

            // 2. Draw painted brush strokes
            let allStrokes = brushStrokes + (activeStroke.map { [$0] } ?? [])
            let minDim = min(fittedRect.width, fittedRect.height)

            for stroke in allStrokes where !stroke.points.isEmpty {
                let lw = max(8.0, stroke.normalizedLineWidth * minDim)
                let color = stroke.isEraser ? Color.white.opacity(0.35) : StudioColors.rose.opacity(0.54)

                if stroke.points.count == 1 {
                    let pt = CGPoint(
                        x: fittedRect.minX + stroke.points[0].x * fittedRect.width,
                        y: fittedRect.minY + stroke.points[0].y * fittedRect.height
                    )
                    let dot = CGRect(x: pt.x - lw * 0.5, y: pt.y - lw * 0.5, width: lw, height: lw)
                    ctx.fill(Path(ellipseIn: dot), with: .color(color))
                } else {
                    var path = Path()
                    for (idx, p) in stroke.points.enumerated() {
                        let pt = CGPoint(
                            x: fittedRect.minX + p.x * fittedRect.width,
                            y: fittedRect.minY + p.y * fittedRect.height
                        )
                        if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                    ctx.stroke(
                        path,
                        with: .color(color),
                        style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Tool Switcher

    private var toolModeBar: some View {
        HStack(spacing: 8) {
            ForEach(StudioEditorTool.allCases) { tool in
                let active = activeTool == tool
                Button {
                    CleanerHaptics.selection()
                    activeTool = tool
                    if tool == .faceShield && faceTargets.isEmpty {
                        runFaceDetection()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tool.icon)
                            .font(.system(size: 12.5, weight: .bold))
                        Text(tool.rawValue)
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundColor(active ? .white : StudioColors.inkPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(active ? StudioColors.emerald : StudioColors.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(active ? Color.clear : StudioColors.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Tool 1 Controls: Smart Object Remover

    private var smartEraseControls: some View {
        StudioCard(padding: 15, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Objekt smart entfernen")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(StudioColors.inkPrimary)
                    Spacer()
                    if hasAnyMask {
                        Button("Markierung leeren") {
                            CleanerHaptics.light()
                            brushStrokes.removeAll()
                            autoMasks.removeAll()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(StudioColors.inkSecondary)
                    }
                }

                Picker("Auswahl-Modus", selection: $eraseInputMode) {
                    ForEach(EraseInputMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if eraseInputMode == .smartTap {
                    Text("Tippe im Bild direkt auf das Objekt (z. B. Pilz, Mülleimer, Schild) — die KI markiert den Umriss automatisch. Du kannst danach im Pinsel-Modus fein nachbessern.")
                        .font(.system(size: 12))
                        .foregroundColor(StudioColors.inkSecondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Pinselgröße")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(StudioColors.inkSecondary)
                            Spacer()
                            Text("\(Int(brushSize * 100))")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                        }
                        Slider(value: $brushSize, in: 0.025...0.18)
                            .tint(StudioColors.rose)
                    }
                }

                Button {
                    runSmartObjectRemoval()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text(hasAnyMask ? "Markiertes Objekt smart entfernen" : "Zuerst Objekt antippen oder anmalen")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(StudioPrimaryButtonStyle(tint: hasAnyMask ? StudioColors.rose : StudioColors.inkTertiary))
                .disabled(!hasAnyMask || isRemovingObject || isDetectingObject)
            }
        }
    }

    // MARK: - Tool 2 Controls: Face Anonymization (Twirl / Blur / Pixel)

    private var faceShieldControls: some View {
        StudioCard(padding: 15, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Gesichter anonymisieren")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Text(isDetectingFaces
                             ? "Suche Gesichter…"
                             : "\(faceTargets.filter(\.isEnabled).count) von \(faceTargets.count) Bereichen aktiv (im Bild antippen zum Ein-/Ausschalten)")
                            .font(.system(size: 12))
                            .foregroundColor(StudioColors.inkSecondary)
                    }
                    Spacer()
                }

                // Style Picker: Wirbel / Verschwommen / Pixel
                HStack(spacing: 8) {
                    ForEach(FaceAnonymizeStyle.allCases) { style in
                        let active = faceStyle == style
                        Button {
                            CleanerHaptics.selection()
                            faceStyle = style
                            schedulePreviewRender()
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: style.icon)
                                    .font(.system(size: 17, weight: .semibold))
                                Text(style.rawValue)
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                            }
                            .foregroundColor(active ? .white : StudioColors.inkPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(active ? StudioColors.indigo : StudioColors.surfaceMuted)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(spacing: 10) {
                    sliderRow(title: "Stärke", value: $faceIntensity, range: 0.25...1.60, tint: StudioColors.indigo)
                    sliderRow(title: "Bereichsgröße", value: $faceScale, range: 0.70...1.55, tint: StudioColors.indigo)
                }

                HStack(spacing: 8) {
                    Button {
                        runFaceDetection()
                    } label: {
                        Label("Neu erkennen", systemImage: "faceid")
                    }
                    .buttonStyle(StudioSecondaryButtonStyle())

                    Button {
                        CleanerHaptics.selection()
                        manualFaceTapMode.toggle()
                    } label: {
                        Label(manualFaceTapMode ? "Tippen aktiv ✓" : "Stelle antippen", systemImage: "plus.circle")
                    }
                    .buttonStyle(StudioSecondaryButtonStyle())

                    if !faceTargets.isEmpty {
                        Button("Alle aus") {
                            for idx in faceTargets.indices { faceTargets[idx].isEnabled = false }
                            schedulePreviewRender()
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(StudioColors.rose)
                    }
                }

                if manualFaceTapMode {
                    Text("Tippe im Foto auf eine beliebige Stelle (z. B. Gesicht im Profil oder Kennzeichen), um dort einen weiteren Wirbel-/Blur-Kreis hinzuzufügen.")
                        .font(.system(size: 12))
                        .foregroundColor(StudioColors.indigo)
                }
            }
        }
    }

    // MARK: - Tool 3 Controls: Filter Presets & Custom Color Grading

    private var filtersAndColorsControls: some View {
        VStack(spacing: 12) {
            // Filter Presets Horizontal Strip
            StudioCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Filter-Presets")
                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Spacer()
                        if filterPreset != .original || !adjustments.isDefault {
                            Button("Alles zurücksetzen") {
                                CleanerHaptics.light()
                                filterPreset = .original
                                adjustments = ColorAdjustments()
                                schedulePreviewRender()
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(StudioColors.rose)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(EditorFilterPreset.allCases) { preset in
                                let active = filterPreset == preset
                                Button {
                                    CleanerHaptics.selection()
                                    filterPreset = preset
                                    schedulePreviewRender()
                                } label: {
                                    Text(preset.rawValue)
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                        .foregroundColor(active ? .white : StudioColors.inkPrimary)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 9)
                                        .background(
                                            Capsule().fill(active ? StudioColors.emerald : StudioColors.surfaceMuted)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Custom Color Sliders Card
            StudioCard(padding: 15, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 11) {
                    Text("Eigene Farb- & Licht-Einstellungen")
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundColor(StudioColors.inkPrimary)

                    sliderRow(title: "Belichtung", value: $adjustments.exposure, range: -1.5...1.5, tint: StudioColors.emerald)
                    sliderRow(title: "Helligkeit", value: $adjustments.brightness, range: -0.30...0.30, tint: StudioColors.emerald)
                    sliderRow(title: "Kontrast", value: $adjustments.contrast, range: 0.60...1.50, tint: StudioColors.sky)
                    sliderRow(title: "Sättigung", value: $adjustments.saturation, range: 0.0...2.0, tint: StudioColors.coral)
                    sliderRow(title: "Wärme (Kühl ↔ Warm)", value: $adjustments.warmth, range: -1.0...1.0, tint: StudioColors.ochre)
                    sliderRow(title: "Farbton (Grün ↔ Magenta)", value: $adjustments.tint, range: -1.0...1.0, tint: StudioColors.plum)
                    sliderRow(title: "Lebendigkeit", value: $adjustments.vibrance, range: -1.0...1.0, tint: StudioColors.teal)
                    sliderRow(title: "Schärfe", value: $adjustments.sharpness, range: 0.0...1.5, tint: StudioColors.indigo)
                    sliderRow(title: "Vignette", value: $adjustments.vignette, range: 0.0...1.5, tint: StudioColors.inkPrimary)
                }
            }
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(StudioColors.inkSecondary)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(StudioColors.inkTertiary)
            }
            Slider(value: value, in: range)
                .tint(tint)
                .onChange(of: value.wrappedValue) { _ in
                    schedulePreviewRender()
                }
        }
    }

    // MARK: - Canvas Gesture Handling

    private func handleCanvasDragChanged(location: CGPoint, fittedRect: CGRect) {
        guard fittedRect.contains(location) else { return }
        let normPt = CGPoint(
            x: max(0, min(1, (location.x - fittedRect.minX) / fittedRect.width)),
            y: max(0, min(1, (location.y - fittedRect.minY) / fittedRect.height))
        )

        if activeTool == .smartErase && eraseInputMode == .brush {
            if activeStroke == nil {
                activeStroke = MaskBrushStroke(points: [normPt], normalizedLineWidth: CGFloat(brushSize), isEraser: false)
            } else {
                activeStroke?.points.append(normPt)
            }
        }
    }

    private func handleCanvasDragEnded(location: CGPoint, translation: CGSize, fittedRect: CGRect) {
        guard fittedRect.contains(location) else {
            if let stroke = activeStroke {
                brushStrokes.append(stroke)
                activeStroke = nil
            }
            return
        }

        let normPt = CGPoint(
            x: max(0, min(1, (location.x - fittedRect.minX) / fittedRect.width)),
            y: max(0, min(1, (location.y - fittedRect.minY) / fittedRect.height))
        )

        if activeTool == .smartErase {
            if eraseInputMode == .brush {
                if let stroke = activeStroke {
                    brushStrokes.append(stroke)
                    activeStroke = nil
                }
            } else if hypot(translation.width, translation.height) < 14 {
                // Smart AI Object Tap Detection!
                runSmartTapDetection(at: normPt)
            }
        } else if activeTool == .faceShield && manualFaceTapMode && hypot(translation.width, translation.height) < 14 {
            CleanerHaptics.medium()
            let boxSize: CGFloat = 0.18
            let manualRect = CGRect(
                x: max(0, min(1 - boxSize, normPt.x - boxSize * 0.5)),
                y: max(0, min(1 - boxSize, normPt.y - boxSize * 0.5)),
                width: boxSize,
                height: boxSize
            )
            faceTargets.append(FaceMaskTarget(id: UUID(), normalizedRect: manualRect, isEnabled: true, isAutoDetected: false))
            schedulePreviewRender()
        }
    }

    // MARK: - Actions & Pipeline Execution

    private func loadNewImage(_ img: UIImage) {
        let normalized = PhotoRankerService.normalizeOrientation(img)
        originalImage = normalized
        workingImage = normalized
        renderedPreview = normalized
        imageUndoStack.removeAll()
        brushStrokes.removeAll()
        autoMasks.removeAll()
        faceTargets.removeAll()
        filterPreset = .original
        adjustments = ColorAdjustments()
        runFaceDetection()
    }

    private func runFaceDetection() {
        guard let base = workingImage else { return }
        isDetectingFaces = true
        Task {
            let detected = await PhotoEditorService.detectFaces(in: base)
            await MainActor.run {
                // Default detected faces OFF until user turns Face Shield on, or ON when already on Face Shield tab!
                let autoEnable = (activeTool == .faceShield)
                faceTargets = detected.map { t in
                    var copy = t
                    copy.isEnabled = autoEnable
                    return copy
                }
                isDetectingFaces = false
                if autoEnable && !faceTargets.isEmpty {
                    schedulePreviewRender()
                }
            }
        }
    }

    private func runSmartTapDetection(at normPt: CGPoint) {
        guard let base = workingImage, !isDetectingObject else { return }
        CleanerHaptics.light()
        isDetectingObject = true
        Task {
            let mask = await SmartObjectRemover.detectObject(at: normPt, in: base)
            await MainActor.run {
                isDetectingObject = false
                if let mask {
                    autoMasks.append(mask)
                    CleanerHaptics.success()
                } else {
                    onToast("info.circle.fill", "Kein klarer Umriss erkannt — nutze kurz den Pinsel!", StudioColors.ochre)
                }
            }
        }
    }

    private func runSmartObjectRemoval() {
        guard let base = workingImage, hasAnyMask else { return }
        CleanerHaptics.medium()
        isRemovingObject = true
        let strokesSnapshot = brushStrokes
        let masksSnapshot = autoMasks

        Task {
            let cleaned = await SmartObjectRemover.removeObjects(
                from: base,
                brushStrokes: strokesSnapshot,
                autoMasks: masksSnapshot
            )
            await MainActor.run {
                isRemovingObject = false
                if let cleaned {
                    imageUndoStack.append(base)
                    workingImage = cleaned
                    brushStrokes.removeAll()
                    autoMasks.removeAll()
                    schedulePreviewRender()
                    CleanerHaptics.success()
                    onToast("sparkles", "Objekt entfernt! Halte „Vorher“ zum Vergleichen.", StudioColors.emerald)
                }
            }
        }
    }

    private func schedulePreviewRender() {
        guard let base = workingImage else { return }
        renderTask?.cancel()
        let facesSnapshot = faceTargets
        let styleSnapshot = faceStyle
        let intensitySnapshot = faceIntensity
        let scaleSnapshot = faceScale
        let filterSnapshot = filterPreset
        let adjSnapshot = adjustments

        renderTask = Task {
            let out = await Task.detached(priority: .userInitiated) {
                PhotoEditorService.render(
                    baseImage: base,
                    faceTargets: facesSnapshot,
                    faceStyle: styleSnapshot,
                    faceIntensity: intensitySnapshot,
                    faceScale: scaleSnapshot,
                    filterPreset: filterSnapshot,
                    adjustments: adjSnapshot,
                    maxDimension: 1080
                )
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                renderedPreview = out
            }
        }
    }

    private func saveFinalImageToGallery() {
        guard let base = workingImage else { return }
        isSaving = true
        let facesSnapshot = faceTargets
        let styleSnapshot = faceStyle
        let intensitySnapshot = faceIntensity
        let scaleSnapshot = faceScale
        let filterSnapshot = filterPreset
        let adjSnapshot = adjustments

        Task {
            let fullRes = await Task.detached(priority: .userInitiated) {
                PhotoEditorService.render(
                    baseImage: base,
                    faceTargets: facesSnapshot,
                    faceStyle: styleSnapshot,
                    faceIntensity: intensitySnapshot,
                    faceScale: scaleSnapshot,
                    filterPreset: filterSnapshot,
                    adjustments: adjSnapshot,
                    maxDimension: nil
                )
            }.value

            let outcome = await PhotoEditorService.saveToPhotoLibrary(fullRes)
            await MainActor.run {
                isSaving = false
                if outcome.success {
                    CleanerHaptics.success()
                    onToast("checkmark.circle.fill", outcome.message, StudioColors.emerald)
                } else {
                    onToast("exclamationmark.triangle.fill", outcome.message, StudioColors.rose)
                }
            }
        }
    }

    private func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }
}
