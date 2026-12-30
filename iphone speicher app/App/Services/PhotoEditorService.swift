import CoreGraphics
import CoreImage
import Foundation
import Photos
import UIKit
import Vision

/// Real-Time Metal/CoreImage Photo Studio Engine (v3):
/// - Exact Anatomical Face Contour Detection via `VNDetectFaceLandmarksRequest` (jawline + forehead curve!)
/// - 5 Anonymization & Blur Brush Styles: Sanft (Gaussian), Milchglas (Frosted Crystal), Pixel, Wirbel (Twirl), Bokeh (Disc)
/// - Combined Auto-Face-Contour Mask + Manual Brush Add / Eraser Refinement!
/// - Pro Filter Presets + 9 Custom Color Grading Sliders + Full-Res Gallery Export
enum PhotoEditorService {

    private static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .highQualityDownsample: true
    ])

    // MARK: - 1. Anatomical Face Contour Detection (VNDetectFaceLandmarksRequest)

    static func detectFaces(in image: UIImage) async -> [FaceMaskTarget] {
        let upImage = PhotoRankerService.normalizeOrientation(image)
        guard let cgImage = upImage.cgImage else { return [] }

        return await Task.detached(priority: .userInitiated) { () -> [FaceMaskTarget] in
            let req = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            guard (try? handler.perform([req])) != nil,
                  let results = req.results else {
                return []
            }

            return results.map { obs in
                let vb = obs.boundingBox // Vision bottom-left (0..1)

                // Convert bounding box to UIImage top-left normalized coordinates
                let rectX = max(0.0, vb.minX)
                let rectY = max(0.0, 1.0 - vb.maxY)
                let normRect = CGRect(x: rectX, y: rectY, width: vb.width, height: vb.height)

                // Build exact anatomical face contour polygon from jawline + forehead arc!
                var contourPts: [CGPoint] = []
                if let landmarks = obs.landmarks,
                   let jaw = landmarks.faceContour,
                   jaw.pointCount >= 5 {

                    // Convert each faceContour point (local to vb, origin bottom-left) -> normalized image top-left
                    func toImageTopLeft(_ localPt: CGPoint) -> CGPoint {
                        let ix = vb.minX + localPt.x * vb.width
                        let iy = 1.0 - (vb.minY + localPt.y * vb.height)
                        return CGPoint(x: max(0, min(1, ix)), y: max(0, min(1, iy)))
                    }

                    let jawPts = jaw.normalizedPoints.map(toImageTopLeft)
                    contourPts.append(contentsOf: jawPts)

                    // Build smooth anatomical forehead arch connecting last jaw point (right temple)
                    // over the eyebrows back to first jaw point (left temple)
                    let leftTemple = jawPts.first ?? CGPoint(x: normRect.minX, y: normRect.midY)
                    let rightTemple = jawPts.last ?? CGPoint(x: normRect.maxX, y: normRect.midY)

                    // Estimate eyebrow height to size forehead naturally even on tilted faces
                    var browTopY = min(leftTemple.y, rightTemple.y) - normRect.height * 0.12
                    if let lb = landmarks.leftEyebrow, let rb = landmarks.rightEyebrow {
                        let browYs = (lb.normalizedPoints + rb.normalizedPoints).map { toImageTopLeft($0).y }
                        if let minBrowY = browYs.min() {
                            browTopY = minBrowY
                        }
                    }

                    let foreheadHeight = normRect.height * 0.30
                    let topCenterX = (leftTemple.x + rightTemple.x) * 0.5
                    let topCenterY = max(0.0, browTopY - foreheadHeight)

                    // Smooth quadratic arch (5 intermediate forehead points right -> top -> left)
                    let archSteps = 6
                    for s in 1..<archSteps {
                        let t = CGFloat(s) / CGFloat(archSteps)
                        let inv = 1.0 - t
                        // Quadratic Bezier from rightTemple -> control(topCenterX, topCenterY - extra) -> leftTemple
                        let ctrlX = topCenterX
                        let ctrlY = max(0.0, topCenterY - foreheadHeight * 0.22)
                        let px = inv * inv * rightTemple.x + 2.0 * inv * t * ctrlX + t * t * leftTemple.x
                        let py = inv * inv * rightTemple.y + 2.0 * inv * t * ctrlY + t * t * leftTemple.y
                        contourPts.append(CGPoint(x: max(0, min(1, px)), y: max(0, min(1, py))))
                    }

                    // Gently expand polygon outward by 7% from centroid so cheeks/chin edges are cleanly covered
                    if !contourPts.isEmpty {
                        let cx = contourPts.map(\.x).reduce(0, +) / CGFloat(contourPts.count)
                        let cy = contourPts.map(\.y).reduce(0, +) / CGFloat(contourPts.count)
                        contourPts = contourPts.map { pt in
                            CGPoint(
                                x: max(0, min(1, cx + (pt.x - cx) * 1.08)),
                                y: max(0, min(1, cy + (pt.y - cy) * 1.08))
                            )
                        }
                    }
                }

                return FaceMaskTarget(
                    id: UUID(),
                    normalizedRect: normRect,
                    contourPoints: contourPts,
                    isEnabled: true, // Auto-apply immediately!
                    isAutoDetected: true
                )
            }
        }.value
    }

    // MARK: - 2. Real-Time GPU Render Pipeline

    static func render(
        baseImage: UIImage,
        faceTargets: [FaceMaskTarget],
        faceBrushStrokes: [MaskBrushStroke],
        faceStyle: FaceAnonymizeStyle,
        faceIntensity: Double,   // 0.25 ... 1.6
        faceScale: Double,       // 0.8 ... 1.4
        softBrushEdges: Bool,
        filterPreset: EditorFilterPreset,
        adjustments: ColorAdjustments
    ) -> UIImage {
        let workingImage = PhotoRankerService.normalizeOrientation(baseImage)
        guard let cgInput = workingImage.cgImage else { return workingImage }
        var ciImage = CIImage(cgImage: cgInput)
        let extent = ciImage.extent

        // Stage A: Face Contour + Brush Anonymization
        let activeFaces = faceTargets.filter(\.isEnabled)
        if !activeFaces.isEmpty || !faceBrushStrokes.isEmpty {
            ciImage = applyFaceAndBrushAnonymization(
                to: ciImage,
                extent: extent,
                targets: activeFaces,
                brushStrokes: faceBrushStrokes,
                style: faceStyle,
                intensity: faceIntensity,
                sizeScale: faceScale,
                softEdges: softBrushEdges
            )
        }

        // Stage B: Filter Preset
        ciImage = applyFilterPreset(filterPreset, to: ciImage)

        // Stage C: Custom Color Grading
        if !adjustments.isDefault {
            ciImage = applyColorAdjustments(adjustments, to: ciImage, extent: extent)
        }

        let finalCI = ciImage.cropped(to: extent)
        guard let outCG = sharedCIContext.createCGImage(finalCI, from: extent) else {
            return workingImage
        }
        return UIImage(cgImage: outCG, scale: 1.0, orientation: .up)
    }

    // MARK: - Anatomical Face-Contour + Multi-Style Brush Anonymization

    private static func applyFaceAndBrushAnonymization(
        to input: CIImage,
        extent: CGRect,
        targets: [FaceMaskTarget],
        brushStrokes: [MaskBrushStroke],
        style: FaceAnonymizeStyle,
        intensity: Double,
        sizeScale: Double,
        softEdges: Bool
    ) -> CIImage {
        guard let combinedMask = buildCombinedFaceAndBrushMask(
            extent: extent,
            targets: targets,
            brushStrokes: brushStrokes,
            sizeScale: sizeScale,
            feather: softEdges && style != .pixel
        ) else {
            return input
        }

        let refDim = max(
            targets.map { max($0.normalizedRect.width * extent.width, $0.normalizedRect.height * extent.height) }.max() ?? 0,
            min(extent.width, extent.height) * 0.22
        )

        switch style {
        case .softBlur:
            // Silky, high-end multi-pass Gaussian blur
            let radius = max(12.0, refDim * 0.14 * CGFloat(intensity))
            guard let blur = CIFilter(name: "CIGaussianBlur") else { return input }
            blur.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            blur.setValue(radius, forKey: kCIInputRadiusKey)
            guard let blurred = blur.outputImage?.cropped(to: extent) else { return input }
            return blend(foreground: blurred, over: input, mask: combinedMask, extent: extent)

        case .frosted:
            // Frosted Glass / Crystal Blur: Crystallize + gentle Gaussian soften!
            let crystalRadius = max(10.0, refDim * 0.085 * CGFloat(intensity))
            var styled = input
            if let cryst = CIFilter(name: "CICrystallize") {
                cryst.setValue(styled.clampedToExtent(), forKey: kCIInputImageKey)
                cryst.setValue(crystalRadius, forKey: kCIInputRadiusKey)
                cryst.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
                if let out = cryst.outputImage?.cropped(to: extent) { styled = out }
            }
            if let soft = CIFilter(name: "CIGaussianBlur") {
                soft.setValue(styled.clampedToExtent(), forKey: kCIInputImageKey)
                soft.setValue(max(3.0, crystalRadius * 0.22), forKey: kCIInputRadiusKey)
                if let out = soft.outputImage?.cropped(to: extent) { styled = out }
            }
            return blend(foreground: styled, over: input, mask: combinedMask, extent: extent)

        case .pixel:
            // Clean crisp Pixel Mosaic
            let pixelScale = max(9.0, refDim * 0.095 * CGFloat(intensity))
            guard let pix = CIFilter(name: "CIPixellate") else { return input }
            pix.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            pix.setValue(pixelScale, forKey: kCIInputScaleKey)
            pix.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
            guard let pixellated = pix.outputImage?.cropped(to: extent) else { return input }
            return blend(foreground: pixellated, over: input, mask: combinedMask, extent: extent)

        case .bokeh:
            // Creamy camera lens Disc Bokeh Blur
            let discRadius = max(11.0, refDim * 0.11 * CGFloat(intensity))
            guard let disc = CIFilter(name: "CIDiscBlur") else { return input }
            disc.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            disc.setValue(discRadius, forKey: kCIInputRadiusKey)
            guard let bokehImg = disc.outputImage?.cropped(to: extent) else { return input }
            return blend(foreground: bokehImg, over: input, mask: combinedMask, extent: extent)

        case .twirl:
            // Twirl distortion centered on each face + also applied on any brush-painted areas via smooth swirl+blur!
            var twirled = input
            for target in targets {
                let cx = target.normalizedRect.midX * extent.width
                let cy = (1.0 - target.normalizedRect.midY) * extent.height
                let faceW = target.normalizedRect.width * extent.width
                let faceH = target.normalizedRect.height * extent.height
                let radius = max(28.0, max(faceW, faceH) * 0.60 * CGFloat(sizeScale))
                let angle = CGFloat.pi * 1.65 * CGFloat(intensity)

                if let twirl = CIFilter(name: "CITwirlDistortion") {
                    twirl.setValue(twirled.clampedToExtent(), forKey: kCIInputImageKey)
                    twirl.setValue(CIVector(x: cx, y: cy), forKey: kCIInputCenterKey)
                    twirl.setValue(radius, forKey: kCIInputRadiusKey)
                    twirl.setValue(angle, forKey: kCIInputAngleKey)
                    if let out = twirl.outputImage?.cropped(to: extent) {
                        twirled = out
                    }
                }
            }
            // If the user also painted manual strokes in Twirl mode, twirl around each stroke's center too!
            for stroke in brushStrokes where !stroke.isEraser && !stroke.points.isEmpty {
                let avgX = stroke.points.map(\.x).reduce(0, +) / CGFloat(stroke.points.count)
                let avgY = stroke.points.map(\.y).reduce(0, +) / CGFloat(stroke.points.count)
                let cx = avgX * extent.width
                let cy = (1.0 - avgY) * extent.height
                let rad = max(36.0, min(extent.width, extent.height) * stroke.normalizedLineWidth * 1.8)
                if let twirl = CIFilter(name: "CITwirlDistortion") {
                    twirl.setValue(twirled.clampedToExtent(), forKey: kCIInputImageKey)
                    twirl.setValue(CIVector(x: cx, y: cy), forKey: kCIInputCenterKey)
                    twirl.setValue(rad, forKey: kCIInputRadiusKey)
                    twirl.setValue(CGFloat.pi * 1.55 * CGFloat(intensity), forKey: kCIInputAngleKey)
                    if let out = twirl.outputImage?.cropped(to: extent) {
                        twirled = out
                    }
                }
            }
            // Blend strictly through the face-contour + brush mask so hair & background outside the face stay crisp!
            return blend(foreground: twirled, over: input, mask: combinedMask, extent: extent)
        }
    }

    /// Draws exact anatomical face contour polygons + user brush additions - user eraser strokes!
    private static func buildCombinedFaceAndBrushMask(
        extent: CGRect,
        targets: [FaceMaskTarget],
        brushStrokes: [MaskBrushStroke],
        sizeScale: Double,
        feather: Bool
    ) -> CIImage? {
        let mw = max(96, Int(min(extent.width, 640)))
        let mh = max(96, Int(CGFloat(mw) * (extent.height / max(1, extent.width))))

        var gray = [UInt8](repeating: 0, count: mw * mh)
        guard let ctx = CGContext(
            data: &gray,
            width: mw,
            height: mh,
            bitsPerComponent: 8,
            bytesPerRow: mw,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        // Flip to top-left UI coordinates so normalized coordinates match 1:1
        ctx.translateBy(x: 0, y: CGFloat(mh))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // 1. Draw each face's exact anatomical polygon (or smooth oval fallback if landmarks unavailable)
        for target in targets {
            if target.contourPoints.count >= 5 {
                let cx = target.contourPoints.map(\.x).reduce(0, +) / CGFloat(target.contourPoints.count)
                let cy = target.contourPoints.map(\.y).reduce(0, +) / CGFloat(target.contourPoints.count)

                ctx.beginPath()
                for (idx, pt) in target.contourPoints.enumerated() {
                    let sx = (cx + (pt.x - cx) * CGFloat(sizeScale)) * CGFloat(mw)
                    let sy = (cy + (pt.y - cy) * CGFloat(sizeScale)) * CGFloat(mh)
                    if idx == 0 {
                        ctx.move(to: CGPoint(x: sx, y: sy))
                    } else {
                        ctx.addLine(to: CGPoint(x: sx, y: sy))
                    }
                }
                ctx.closePath()
                ctx.fillPath()
            } else {
                let r = target.normalizedRect
                let sw = r.width * CGFloat(sizeScale) * CGFloat(mw)
                let sh = r.height * CGFloat(sizeScale) * CGFloat(mh)
                let cx = r.midX * CGFloat(mw)
                let cy = r.midY * CGFloat(mh)
                ctx.fillEllipse(in: CGRect(x: cx - sw * 0.5, y: cy - sh * 0.5, width: sw, height: sh))
            }
        }

        // 2. Apply user Brush Additions (white) & Eraser Strokes (black) cleanly on top!
        let minDim = CGFloat(min(mw, mh))
        for stroke in brushStrokes where !stroke.points.isEmpty {
            let colorVal: CGFloat = stroke.isEraser ? 0.0 : 1.0
            ctx.setStrokeColor(gray: colorVal, alpha: 1.0)
            ctx.setFillColor(gray: colorVal, alpha: 1.0)
            let lw = max(6.0, stroke.normalizedLineWidth * minDim)
            ctx.setLineWidth(lw)

            if stroke.points.count == 1 {
                let pt = CGPoint(x: stroke.points[0].x * CGFloat(mw), y: stroke.points[0].y * CGFloat(mh))
                ctx.fillEllipse(in: CGRect(x: pt.x - lw * 0.5, y: pt.y - lw * 0.5, width: lw, height: lw))
            } else {
                ctx.beginPath()
                for (idx, p) in stroke.points.enumerated() {
                    let pt = CGPoint(x: p.x * CGFloat(mw), y: p.y * CGFloat(mh))
                    if idx == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
                }
                ctx.strokePath()
            }
        }

        guard let maskCG = ctx.makeImage() else { return nil }
        let sx = extent.width / CGFloat(mw)
        let sy = extent.height / CGFloat(mh)
        var maskCI = CIImage(cgImage: maskCG).transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        if feather, let blur = CIFilter(name: "CIGaussianBlur") {
            let featherRadius = max(8.0, min(extent.width, extent.height) * 0.018)
            blur.setValue(maskCI.clampedToExtent(), forKey: kCIInputImageKey)
            blur.setValue(featherRadius, forKey: kCIInputRadiusKey)
            if let soft = blur.outputImage?.cropped(to: extent) {
                maskCI = soft
            }
        }
        return maskCI.cropped(to: extent)
    }

    private static func blend(foreground: CIImage, over background: CIImage, mask: CIImage, extent: CGRect) -> CIImage {
        guard let blend = CIFilter(name: "CIBlendWithMask") else { return background }
        blend.setValue(foreground, forKey: kCIInputImageKey)
        blend.setValue(background, forKey: kCIInputBackgroundImageKey)
        blend.setValue(mask, forKey: kCIInputMaskImageKey)
        return blend.outputImage?.cropped(to: extent) ?? background
    }

    // MARK: - Filter Presets

    private static func applyFilterPreset(_ preset: EditorFilterPreset, to input: CIImage) -> CIImage {
        switch preset {
        case .original:
            return input
        case .blackAndWhite:
            return applySingleFilter("CIPhotoEffectMono", to: input)
        case .noir:
            return applySingleFilter("CIPhotoEffectNoir", to: input)
        case .warmFilm:
            return applySingleFilter("CIPhotoEffectTransfer", to: input)
        case .coolStudio:
            return applySingleFilter("CIPhotoEffectProcess", to: input)
        case .fade:
            return applySingleFilter("CIPhotoEffectFade", to: input)
        case .chrome:
            return applySingleFilter("CIPhotoEffectChrome", to: input)
        case .vivid:
            var img = input
            if let vib = CIFilter(name: "CIVibrance") {
                vib.setValue(img, forKey: kCIInputImageKey)
                vib.setValue(0.42, forKey: "inputAmount")
                if let out = vib.outputImage { img = out }
            }
            if let cc = CIFilter(name: "CIColorControls") {
                cc.setValue(img, forKey: kCIInputImageKey)
                cc.setValue(1.16, forKey: kCIInputSaturationKey)
                cc.setValue(1.08, forKey: kCIInputContrastKey)
                if let out = cc.outputImage { img = out }
            }
            return img
        }
    }

    private static func applySingleFilter(_ name: String, to input: CIImage) -> CIImage {
        guard let filter = CIFilter(name: name) else { return input }
        filter.setValue(input, forKey: kCIInputImageKey)
        return filter.outputImage ?? input
    }

    // MARK: - Custom Color Grading Pipeline

    private static func applyColorAdjustments(_ adj: ColorAdjustments, to input: CIImage, extent: CGRect) -> CIImage {
        var img = input

        if abs(adj.exposure) > 0.01, let f = CIFilter(name: "CIExposureAdjust") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.exposure, forKey: kCIInputEVKey)
            if let out = f.outputImage { img = out }
        }

        if abs(adj.brightness) > 0.005 || abs(adj.contrast - 1.0) > 0.005 || abs(adj.saturation - 1.0) > 0.005,
           let f = CIFilter(name: "CIColorControls") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.brightness, forKey: kCIInputBrightnessKey)
            f.setValue(adj.contrast, forKey: kCIInputContrastKey)
            f.setValue(adj.saturation, forKey: kCIInputSaturationKey)
            if let out = f.outputImage { img = out }
        }

        if abs(adj.warmth) > 0.01 || abs(adj.tint) > 0.01,
           let f = CIFilter(name: "CITemperatureAndTint") {
            f.setValue(img, forKey: kCIInputImageKey)
            let tempShift = 6500.0 + adj.warmth * 2400.0
            let tintShift = adj.tint * 55.0
            f.setValue(CIVector(x: 6500.0, y: 0.0), forKey: "inputNeutral")
            f.setValue(CIVector(x: CGFloat(tempShift), y: CGFloat(tintShift)), forKey: "inputTargetNeutral")
            if let out = f.outputImage { img = out }
        }

        if abs(adj.vibrance) > 0.01, let f = CIFilter(name: "CIVibrance") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.vibrance, forKey: "inputAmount")
            if let out = f.outputImage { img = out }
        }

        if adj.sharpness > 0.01, let f = CIFilter(name: "CISharpenLuminance") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.sharpness, forKey: kCIInputSharpnessKey)
            if let out = f.outputImage { img = out }
        }

        if adj.vignette > 0.01, let f = CIFilter(name: "CIVignette") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.vignette, forKey: kCIInputIntensityKey)
            f.setValue(1.8, forKey: kCIInputRadiusKey)
            if let out = f.outputImage { img = out }
        }

        return img.cropped(to: extent)
    }

    // MARK: - Downsample & Gallery Export Helpers

    static func makePreviewBase(_ image: UIImage, maxSide: CGFloat = 1150) -> UIImage {
        let normalized = PhotoRankerService.normalizeOrientation(image)
        let w = normalized.size.width
        let h = normalized.size.height
        let longest = max(w, h)
        guard longest > maxSide else { return normalized }

        let ratio = maxSide / longest
        let newSize = CGSize(width: (w * ratio).rounded(), height: (h * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            normalized.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    static func saveToPhotoLibrary(_ image: UIImage) async -> (success: Bool, message: String) {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return (false, "Bitte erlaube den Foto-Zugriff zum Speichern in den iPhone-Einstellungen.")
        }

        let normalized = PhotoRankerService.normalizeOrientation(image)
        guard let jpegData = normalized.jpegData(compressionQuality: 0.94) else {
            return (false, "Bild konnte nicht als JPEG exportiert werden.")
        }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: jpegData, options: nil)
                req.creationDate = Date()
            }
            return (true, "Bearbeitetes Foto in deiner Galerie gespeichert!")
        } catch {
            return (false, "Speichern fehlgeschlagen: \(error.localizedDescription)")
        }
    }
}
