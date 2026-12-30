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
    case eraser = "Radierer"

    var id: String { rawValue }
}

/// Interactive Full-Featured Photo Studio (v3):
/// 1. Full-Native-Res Local-ROI Smart Object Removal (Tap AI Subject Cutout + Brush + Eraser + 3-Level Coherent PatchMatch)
/// 2. Instant Anatomical Face-Contour Anonymization (Auto-applied! 5 Styles: Sanft / Milchglas / Pixel / Wirbel / Bokeh + Direct Brush & Eraser Refinement)
/// 3. Filter Presets + 9 Custom Color Grading Sliders + Full-Res Gallery Export
struct PhotoEditorView: View {
    @Binding var sourceImage: UIImage?
    let onToast: (String, String, Color) -> Void

    @State private var activeTool: StudioEditorTool = .smartErase
    @State private var pickerItem: PhotosPickerItem? = nil

    // Full-res image history + cached fast 1150px preview base for 60fps live editing
    @State private var originalImage: UIImage? = nil
    @State private var workingImage: UIImage? = nil
    @State private var previewBaseImage: UIImage? = nil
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

    // Face Contour & Multi-Style Brush Anonymization State
    @State private var faceTargets: [FaceMaskTarget] = []
    @State private var isDetectingFaces: Bool = false
    @State private var hasActivatedFaceShield: Bool = false
    @State private var faceStyle: FaceAnonymizeStyle = .softBlur
    @State private var faceIntensity: Double = 1.05
    @State private var faceScale: Double = 1.04
    @State private var faceBrushMode: FaceBrushMode = .addBlur
    @State private var faceBrushSize: Double = 0.075
    @State private var softBrushEdges: Bool = true
    @State private var faceBrushStrokes: [MaskBrushStroke] = []
    @State private var activeFaceStroke: MaskBrushStroke? = nil
    @State private var showFaceContours: Bool = false

    // Filter & Custom Color State
    @State private var filterPreset: EditorFilterPreset = .original
    @State private var adjustments: ColorAdjustments = ColorAdjustments()

    // Compare & Export State
    @State private var isComparingOriginal: Bool = false
    @State private var isSaving: Bool = false
    @State private var renderTask: Task<Void, Never>? = nil

    private var hasAnyEraseMask: Bool {
        !brushStrokes.isEmpty || !autoMasks.isEmpty || activeStroke != nil
    }

    var body: some View {
        VStack(spacing: 12) {
            if let displayImg = (isComparingOriginal ? originalImage : (renderedPreview ?? previewBaseImage ?? workingImage)) {
                // Top Action Bar (Change Photo / Compare / Undo / Save)
                editorTopActions

                // Interactive Image Stage
                imageCanvasStage(displayImage: displayImg)
                    .frame(height: 375)
                    .padding(.horizontal, 16)

                // Tool-Specific Control Deck
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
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

                        Text("Entferne störende Objekte in voller Auflösung, verdecke Gesichter automatisch entlang ihrer exakten Kontur mit 5 Blur-Styles & Pinsel oder erstelle eigene Farb-Looks.")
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
                        previewBaseImage = PhotoEditorService.makePreviewBase(prev)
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

                // Overlay 1: Smart Erase Mask Visualization (Auto Masks + Brush - Eraser)
                if activeTool == .smartErase && !isComparingOriginal {
                    eraseMaskOverlayCanvas(fittedRect: fittedRect)
                }

                // Overlay 2: Optional Anatomical Face Contour Outline + Live Face Brush Feedback
                if activeTool == .faceShield && !isComparingOriginal {
                    faceOverlayCanvas(fittedRect: fittedRect)
                }

                // Loading Indicator Overlay (Smart Detection or Native-Res PatchMatch Removal)
                if isRemovingObject || isDetectingObject {
                    ZStack {
                        Color.black.opacity(0.45)
                        VStack(spacing: 10) {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(1.2)
                            Text(isRemovingObject ? "Entferne Objekt in HD & passe Licht an…" : "Erkenne Objekt-Umriss…")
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

    private func eraseMaskOverlayCanvas(fittedRect: CGRect) -> some View {
        Canvas { ctx, _ in
            ctx.drawLayer { layer in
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
                                layer.fill(Path(r), with: .color(StudioColors.rose.opacity(0.46)))
                            }
                        }
                    }
                }

                // 2. Draw painted brush & eraser strokes cleanly (eraser punches out the red mask!)
                let allStrokes = brushStrokes + (activeStroke.map { [$0] } ?? [])
                let minDim = min(fittedRect.width, fittedRect.height)

                for stroke in allStrokes where !stroke.points.isEmpty {
                    let lw = max(8.0, stroke.normalizedLineWidth * minDim)
                    layer.blendMode = stroke.isEraser ? .destinationOut : .normal
                    let color = stroke.isEraser ? Color.black : StudioColors.rose.opacity(0.54)

                    if stroke.points.count == 1 {
                        let pt = CGPoint(
                            x: fittedRect.minX + stroke.points[0].x * fittedRect.width,
                            y: fittedRect.minY + stroke.points[0].y * fittedRect.height
                        )
                        let dot = CGRect(x: pt.x - lw * 0.5, y: pt.y - lw * 0.5, width: lw, height: lw)
                        layer.fill(Path(ellipseIn: dot), with: .color(color))
                    } else {
                        var path = Path()
                        for (idx, p) in stroke.points.enumerated() {
                            let pt = CGPoint(
                                x: fittedRect.minX + p.x * fittedRect.width,
                                y: fittedRect.minY + p.y * fittedRect.height
                            )
                            if idx == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                        }
                        layer.stroke(
                            path,
                            with: .color(color),
                            style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func faceOverlayCanvas(fittedRect: CGRect) -> some View {
        Canvas { ctx, _ in
            // 1. Optional exact anatomical contour preview (only when user enables "Kontur")
            if showFaceContours {
                for target in faceTargets {
                    let strokeColor = target.isEnabled ? StudioColors.emerald : Color.white.opacity(0.65)
                    let style = StrokeStyle(lineWidth: target.isEnabled ? 2.0 : 1.3, dash: target.isEnabled ? [] : [5, 4])

                    if target.contourPoints.count >= 5 {
                        let cx = target.contourPoints.map(\.x).reduce(0, +) / CGFloat(target.contourPoints.count)
                        let cy = target.contourPoints.map(\.y).reduce(0, +) / CGFloat(target.contourPoints.count)
                        var path = Path()
                        for (idx, pt) in target.contourPoints.enumerated() {
                            let sx = fittedRect.minX + (cx + (pt.x - cx) * CGFloat(faceScale)) * fittedRect.width
                            let sy = fittedRect.minY + (cy + (pt.y - cy) * CGFloat(faceScale)) * fittedRect.height
                            if idx == 0 { path.move(to: CGPoint(x: sx, y: sy)) }
                            else { path.addLine(to: CGPoint(x: sx, y: sy)) }
                        }
                        path.closeSubpath()
                        ctx.stroke(path, with: .color(strokeColor), style: style)
                    } else {
                        let r = target.normalizedRect
                        let sw = r.width * CGFloat(faceScale) * fittedRect.width
                        let sh = r.height * CGFloat(faceScale) * fittedRect.height
                        let cx = fittedRect.minX + r.midX * fittedRect.width
                        let cy = fittedRect.minY + r.midY * fittedRect.height
                        let oval = CGRect(x: cx - sw * 0.5, y: cy - sh * 0.5, width: sw, height: sh)
                        ctx.stroke(Path(ellipseIn: oval), with: .color(strokeColor), style: style)
                    }
                }
            }

            // 2. Live visual feedback while painting a face blur/eraser brush stroke
            if let stroke = activeFaceStroke, !stroke.points.isEmpty {
                let minDim = min(fittedRect.width, fittedRect.height)
                let lw = max(8.0, stroke.normalizedLineWidth * minDim)
                let tint = stroke.isEraser ? Color.white.opacity(0.45) : StudioColors.indigo.opacity(0.42)

                if stroke.points.count == 1 {
                    let pt = CGPoint(
                        x: fittedRect.minX + stroke.points[0].x * fittedRect.width,
                        y: fittedRect.minY + stroke.points[0].y * fittedRect.height
                    )
                    let dot = CGRect(x: pt.x - lw * 0.5, y: pt.y - lw * 0.5, width: lw, height: lw)
                    ctx.fill(Path(ellipseIn: dot), with: .color(tint))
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
                        with: .color(tint),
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
                    if tool == .faceShield {
                        activateFaceShieldIfNeeded()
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

    // MARK: - Tool 1 Controls: HD Local-ROI Smart Object Remover

    private var smartEraseControls: some View {
        StudioCard(padding: 15, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Objekt smart entfernen (HD)")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(StudioColors.inkPrimary)
                    Spacer()
                    if !brushStrokes.isEmpty {
                        Button {
                            CleanerHaptics.light()
                            _ = brushStrokes.popLast()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(StudioColors.inkSecondary)
                                .padding(6)
                                .background(Circle().fill(StudioColors.surfaceMuted))
                        }
                    }
                    if hasAnyEraseMask {
                        Button("Leeren") {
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
                    Text("Tippe im Bild direkt auf das Objekt (z. B. Pilz auf Wiese, Schild, Person) — die KI erkennt den Umriss. Rekonstruiert lokal in voller Auflösung ohne Verpixeln!")
                        .font(.system(size: 12))
                        .foregroundColor(StudioColors.inkSecondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(eraseInputMode == .eraser ? "Radierer-Größe" : "Pinselgröße")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(StudioColors.inkSecondary)
                            Spacer()
                            Text("\(Int(brushSize * 100))")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                        }
                        Slider(value: $brushSize, in: 0.025...0.18)
                            .tint(eraseInputMode == .eraser ? StudioColors.inkSecondary : StudioColors.rose)
                    }
                }

                Button {
                    runSmartObjectRemoval()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text(hasAnyEraseMask ? "Markiertes Objekt sauber entfernen" : "Zuerst Objekt antippen oder anmalen")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(StudioPrimaryButtonStyle(tint: hasAnyEraseMask ? StudioColors.rose : StudioColors.inkTertiary))
                .disabled(!hasAnyEraseMask || isRemovingObject || isDetectingObject)
            }
        }
    }

    // MARK: - Tool 2 Controls: Instant Face-Contour Blur + Multi-Style Brush

    private var faceShieldControls: some View {
        StudioCard(padding: 15, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Gesichter & Unschärfe-Pinsel")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Text(isDetectingFaces
                             ? "Erkenne Gesichtskonturen…"
                             : "\(faceTargets.filter(\.isEnabled).count) von \(faceTargets.count) Gesichtern automatisch verdeckt")
                            .font(.system(size: 12))
                            .foregroundColor(StudioColors.inkSecondary)
                    }
                    Spacer()

                    Button {
                        CleanerHaptics.selection()
                        showFaceContours.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showFaceContours ? "eye.fill" : "eye.slash")
                                .font(.system(size: 11, weight: .bold))
                            Text("Kontur")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                        }
                        .foregroundColor(showFaceContours ? StudioColors.emerald : StudioColors.inkSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(showFaceContours ? StudioColors.emerald.opacity(0.14) : StudioColors.surfaceMuted))
                    }
                    .buttonStyle(.plain)
                }

                // 5 Blur / Anonymization Styles (apply to BOTH detected face contours AND brush strokes!)
                ScrollView(.horizontal, showsIndicators: false) {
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
                                        .font(.system(size: 16, weight: .semibold))
                                    Text(style.rawValue)
                                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                }
                                .foregroundColor(active ? .white : StudioColors.inkPrimary)
                                .frame(width: 72)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .fill(active ? StudioColors.indigo : StudioColors.surfaceMuted)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Direct Brush Refinement Controls (paint right on the image!)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Mit Pinsel direkt im Foto nachhelfen")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Spacer()
                        if !faceBrushStrokes.isEmpty {
                            Button {
                                CleanerHaptics.light()
                                _ = faceBrushStrokes.popLast()
                                schedulePreviewRender()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundColor(StudioColors.inkPrimary)
                                    .padding(6)
                                    .background(Circle().fill(StudioColors.surface))
                            }
                            Button("Pinsel leeren") {
                                CleanerHaptics.light()
                                faceBrushStrokes.removeAll()
                                schedulePreviewRender()
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(StudioColors.rose)
                        }
                    }

                    Picker("Pinselmodus", selection: $faceBrushMode) {
                        ForEach(FaceBrushMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("Pinselgröße")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(StudioColors.inkSecondary)
                            Spacer()
                            Text("\(Int(faceBrushSize * 100))")
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(StudioColors.inkTertiary)
                        }
                        Slider(value: $faceBrushSize, in: 0.025...0.16)
                            .tint(faceBrushMode == .eraseBlur ? StudioColors.inkSecondary : StudioColors.indigo)
                    }

                    Toggle(isOn: $softBrushEdges) {
                        Text("Weicher Übergang (ohne harte Ränder)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(StudioColors.inkPrimary)
                    }
                    .tint(StudioColors.indigo)
                    .onChange(of: softBrushEdges) { _ in
                        schedulePreviewRender()
                    }
                }
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 14).fill(StudioColors.surfaceMuted.opacity(0.65)))

                // Intensity & Contour Scale Sliders
                VStack(spacing: 9) {
                    sliderRow(title: "Effekt-Stärke", value: $faceIntensity, range: 0.25...1.60, tint: StudioColors.indigo)
                    sliderRow(title: "Kontur-Abdeckung", value: $faceScale, range: 0.80...1.40, tint: StudioColors.indigo)
                }

                // Individual Face Toggle Pills (keep face clean on canvas without clunky boxes!)
                if !faceTargets.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Erkannte Gesichter einzeln umschalten:")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(StudioColors.inkSecondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(Array(faceTargets.indices), id: \.self) { idx in
                                    let active = faceTargets[idx].isEnabled
                                    Button {
                                        CleanerHaptics.selection()
                                        faceTargets[idx].isEnabled.toggle()
                                        schedulePreviewRender()
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 11, weight: .bold))
                                            Text("Gesicht \(idx + 1)")
                                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                        }
                                        .foregroundColor(active ? .white : StudioColors.inkPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(active ? StudioColors.emerald : StudioColors.surfaceMuted))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        runFaceDetection(forceEnable: true)
                    } label: {
                        Label("Neu erkennen", systemImage: "faceid")
                    }
                    .buttonStyle(StudioSecondaryButtonStyle())

                    if !faceTargets.isEmpty {
                        let anyOff = faceTargets.contains { !$0.isEnabled }
                        Button(anyOff ? "Alle an" : "Alle aus") {
                            CleanerHaptics.selection()
                            for idx in faceTargets.indices {
                                faceTargets[idx].isEnabled = anyOff
                            }
                            schedulePreviewRender()
                        }
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .foregroundColor(anyOff ? StudioColors.emerald : StudioColors.rose)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Capsule().fill((anyOff ? StudioColors.emerald : StudioColors.rose).opacity(0.12)))
                    }
                }
            }
        }
    }

    // MARK: - Tool 3 Controls: Filter Presets & Custom Color Grading

    private var filtersAndColorsControls: some View {
        VStack(spacing: 12) {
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

        if activeTool == .smartErase && (eraseInputMode == .brush || eraseInputMode == .eraser) {
            if activeStroke == nil {
                activeStroke = MaskBrushStroke(
                    points: [normPt],
                    normalizedLineWidth: CGFloat(brushSize),
                    isEraser: eraseInputMode == .eraser
                )
            } else {
                activeStroke?.points.append(normPt)
            }
        } else if activeTool == .faceShield {
            // Direct Face Blur / Eraser Brush right on the photo!
            if activeFaceStroke == nil {
                activeFaceStroke = MaskBrushStroke(
                    points: [normPt],
                    normalizedLineWidth: CGFloat(faceBrushSize),
                    isEraser: faceBrushMode == .eraseBlur
                )
            } else {
                activeFaceStroke?.points.append(normPt)
            }
        }
    }

    private func handleCanvasDragEnded(location: CGPoint, translation: CGSize, fittedRect: CGRect) {
        if activeTool == .faceShield {
            if let stroke = activeFaceStroke {
                faceBrushStrokes.append(stroke)
                activeFaceStroke = nil
                schedulePreviewRender()
            }
            return
        }

        if activeTool == .smartErase && (eraseInputMode == .brush || eraseInputMode == .eraser) {
            if let stroke = activeStroke {
                brushStrokes.append(stroke)
                activeStroke = nil
            }
            return
        }

        guard fittedRect.contains(location) else { return }
        let normPt = CGPoint(
            x: max(0, min(1, (location.x - fittedRect.minX) / fittedRect.width)),
            y: max(0, min(1, (location.y - fittedRect.minY) / fittedRect.height))
        )

        if activeTool == .smartErase && eraseInputMode == .smartTap && hypot(translation.width, translation.height) < 14 {
            runSmartTapDetection(at: normPt)
        }
    }

    // MARK: - Actions & Pipeline Execution

    private func loadNewImage(_ img: UIImage) {
        let normalized = PhotoRankerService.normalizeOrientation(img)
        let previewBase = PhotoEditorService.makePreviewBase(normalized)
        originalImage = normalized
        workingImage = normalized
        previewBaseImage = previewBase
        renderedPreview = previewBase
        imageUndoStack.removeAll()
        brushStrokes.removeAll()
        autoMasks.removeAll()
        faceTargets.removeAll()
        faceBrushStrokes.removeAll()
        activeStroke = nil
        activeFaceStroke = nil
        filterPreset = .original
        adjustments = ColorAdjustments()
        hasActivatedFaceShield = (activeTool == .faceShield)
        runFaceDetection(forceEnable: activeTool == .faceShield)
    }

    private func activateFaceShieldIfNeeded() {
        guard !hasActivatedFaceShield else { return }
        hasActivatedFaceShield = true
        if faceTargets.isEmpty && !isDetectingFaces {
            runFaceDetection(forceEnable: true)
        } else if !faceTargets.isEmpty {
            for idx in faceTargets.indices {
                faceTargets[idx].isEnabled = true
            }
            schedulePreviewRender()
        }
    }

    private func runFaceDetection(forceEnable: Bool) {
        guard let base = previewBaseImage ?? workingImage else { return }
        isDetectingFaces = true
        Task {
            let detected = await PhotoEditorService.detectFaces(in: base)
            await MainActor.run {
                let shouldEnable = forceEnable || hasActivatedFaceShield || activeTool == .faceShield
                faceTargets = detected.map { t in
                    var copy = t
                    copy.isEnabled = shouldEnable
                    return copy
                }
                isDetectingFaces = false
                if shouldEnable && !faceTargets.isEmpty {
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
        guard let base = workingImage, hasAnyEraseMask else { return }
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
                    previewBaseImage = PhotoEditorService.makePreviewBase(cleaned)
                    brushStrokes.removeAll()
                    autoMasks.removeAll()
                    schedulePreviewRender()
                    CleanerHaptics.success()
                    onToast("sparkles", "Objekt sauber entfernt! Halte „Vorher“ zum Vergleichen.", StudioColors.emerald)
                }
            }
        }
    }

    private func schedulePreviewRender() {
        guard let base = previewBaseImage ?? workingImage else { return }
        renderTask?.cancel()
        let facesSnapshot = faceTargets
        let faceStrokesSnapshot = faceBrushStrokes
        let styleSnapshot = faceStyle
        let intensitySnapshot = faceIntensity
        let scaleSnapshot = faceScale
        let softEdgesSnapshot = softBrushEdges
        let filterSnapshot = filterPreset
        let adjSnapshot = adjustments

        renderTask = Task {
            let out = await Task.detached(priority: .userInitiated) {
                PhotoEditorService.render(
                    baseImage: base,
                    faceTargets: facesSnapshot,
                    faceBrushStrokes: faceStrokesSnapshot,
                    faceStyle: styleSnapshot,
                    faceIntensity: intensitySnapshot,
                    faceScale: scaleSnapshot,
                    softBrushEdges: softEdgesSnapshot,
                    filterPreset: filterSnapshot,
                    adjustments: adjSnapshot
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
        let faceStrokesSnapshot = faceBrushStrokes
        let styleSnapshot = faceStyle
        let intensitySnapshot = faceIntensity
        let scaleSnapshot = faceScale
        let softEdgesSnapshot = softBrushEdges
        let filterSnapshot = filterPreset
        let adjSnapshot = adjustments

        Task {
            let fullRes = await Task.detached(priority: .userInitiated) {
                PhotoEditorService.render(
                    baseImage: base,
                    faceTargets: facesSnapshot,
                    faceBrushStrokes: faceStrokesSnapshot,
                    faceStyle: styleSnapshot,
                    faceIntensity: intensitySnapshot,
                    faceScale: scaleSnapshot,
                    softBrushEdges: softEdgesSnapshot,
                    filterPreset: filterSnapshot,
                    adjustments: adjSnapshot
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
