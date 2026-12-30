import CoreGraphics
import CoreImage
import Foundation
import Photos
import UIKit
import Vision

/// Real-Time Metal/CoreImage Photo Studio Engine:
/// - Automatic Vision Face Detection + Face Anonymization (Twirl / Blur / Pixel) + Manual Spots
/// - Pro Filter Presets (B&W, Noir, Warm Film, Cool, Vivid, Fade, Chrome)
/// - Full Custom Color Grading (Exposure, Brightness, Contrast, Saturation, Warmth, Tint, Vibrance, Sharpness, Vignette)
/// - High-Resolution Export directly to the iPhone Photo Library
enum PhotoEditorService {

    private static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .highQualityDownsample: true
    ])

    // MARK: - 1. Automatic Vision Face Detection

    static func detectFaces(in image: UIImage) async -> [FaceMaskTarget] {
        let upImage = PhotoRankerService.normalizeOrientation(image)
        guard let cgImage = upImage.cgImage else { return [] }

        return await Task.detached(priority: .userInitiated) { () -> [FaceMaskTarget] in
            let req = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            guard (try? handler.perform([req])) != nil,
                  let results = req.results else {
                return []
            }

            return results.map { obs in
                let vb = obs.boundingBox // Vision: origin bottom-left
                // Convert to UIImage top-left normalized rect and gently pad around chin/forehead
                let padW = vb.width * 0.18
                let padH = vb.height * 0.24
                let x = max(0.0, vb.minX - padW)
                let y = max(0.0, (1.0 - vb.maxY) - padH)
                let w = min(1.0 - x, vb.width + padW * 2.0)
                let h = min(1.0 - y, vb.height + padH * 2.0)
                return FaceMaskTarget(
                    id: UUID(),
                    normalizedRect: CGRect(x: x, y: y, width: w, height: h),
                    isEnabled: true,
                    isAutoDetected: true
                )
            }
        }.value
    }

    // MARK: - 2. Real-Time GPU Render Pipeline

    static func render(
        baseImage: UIImage,
        faceTargets: [FaceMaskTarget],
        faceStyle: FaceAnonymizeStyle,
        faceIntensity: Double, // 0.2 ... 1.5
        faceScale: Double,     // 0.7 ... 1.5
        filterPreset: EditorFilterPreset,
        adjustments: ColorAdjustments,
        maxDimension: CGFloat? = 1100
    ) -> UIImage {
        let workingImage: UIImage
        if let maxDim = maxDimension {
            workingImage = downsampleForPreview(baseImage, maxSide: maxDim)
        } else {
            workingImage = PhotoRankerService.normalizeOrientation(baseImage)
        }

        guard let cgInput = workingImage.cgImage else { return workingImage }
        var ciImage = CIImage(cgImage: cgInput)
        let extent = ciImage.extent

        // Stage A: Face Anonymization (Twirl / Gaussian Blur / Pixel Mosaic)
        let activeFaces = faceTargets.filter(\.isEnabled)
        if !activeFaces.isEmpty {
            ciImage = applyFaceAnonymization(
                to: ciImage,
                extent: extent,
                targets: activeFaces,
                style: faceStyle,
                intensity: faceIntensity,
                sizeScale: faceScale
            )
        }

        // Stage B: Filter Preset
        ciImage = applyFilterPreset(filterPreset, to: ciImage)

        // Stage C: Custom Color Adjustments
        if !adjustments.isDefault {
            ciImage = applyColorAdjustments(adjustments, to: ciImage, extent: extent)
        }

        let finalCI = ciImage.cropped(to: extent)
        guard let outCG = sharedCIContext.createCGImage(finalCI, from: extent) else {
            return workingImage
        }
        return UIImage(cgImage: outCG, scale: 1.0, orientation: .up)
    }

    // MARK: - Face Anonymization Filters

    private static func applyFaceAnonymization(
        to input: CIImage,
        extent: CGRect,
        targets: [FaceMaskTarget],
        style: FaceAnonymizeStyle,
        intensity: Double,
        sizeScale: Double
    ) -> CIImage {
        var current = input

        switch style {
        case .twirl:
            // Classic Twirl Distortion centered cleanly on each face!
            for target in targets {
                let cx = target.normalizedRect.midX * extent.width
                let cy = (1.0 - target.normalizedRect.midY) * extent.height
                let faceW = target.normalizedRect.width * extent.width
                let faceH = target.normalizedRect.height * extent.height
                let radius = max(24.0, max(faceW, faceH) * 0.62 * CGFloat(sizeScale))
                let angle = CGFloat.pi * 1.65 * CGFloat(intensity)

                if let twirl = CIFilter(name: "CITwirlDistortion") {
                    twirl.setValue(current.clampedToExtent(), forKey: kCIInputImageKey)
                    twirl.setValue(CIVector(x: cx, y: cy), forKey: kCIInputCenterKey)
                    twirl.setValue(radius, forKey: kCIInputRadiusKey)
                    twirl.setValue(angle, forKey: kCIInputAngleKey)
                    if let out = twirl.outputImage?.cropped(to: extent) {
                        current = out
                    }
                }
            }
            return current

        case .blur:
            let avgFaceDim = targets.map {
                max($0.normalizedRect.width * extent.width, $0.normalizedRect.height * extent.height)
            }.max() ?? (min(extent.width, extent.height) * 0.20)
            let blurRadius = max(8.0, avgFaceDim * 0.14 * CGFloat(intensity))

            guard let blurFilter = CIFilter(name: "CIGaussianBlur") else { return current }
            blurFilter.setValue(current.clampedToExtent(), forKey: kCIInputImageKey)
            blurFilter.setValue(blurRadius, forKey: kCIInputRadiusKey)
            guard let blurred = blurFilter.outputImage?.cropped(to: extent),
                  let maskCI = buildFeatheredOvalMask(extent: extent, targets: targets, sizeScale: sizeScale, feather: true) else {
                return current
            }
            return blend(foreground: blurred, over: current, mask: maskCI, extent: extent)

        case .pixel:
            let avgFaceDim = targets.map {
                max($0.normalizedRect.width * extent.width, $0.normalizedRect.height * extent.height)
            }.max() ?? (min(extent.width, extent.height) * 0.20)
            let pixelScale = max(7.0, avgFaceDim * 0.11 * CGFloat(intensity))

            guard let pixFilter = CIFilter(name: "CIPixellate") else { return current }
            pixFilter.setValue(current.clampedToExtent(), forKey: kCIInputImageKey)
            pixFilter.setValue(pixelScale, forKey: kCIInputScaleKey)
            pixFilter.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
            guard let pixellated = pixFilter.outputImage?.cropped(to: extent),
                  let maskCI = buildFeatheredOvalMask(extent: extent, targets: targets, sizeScale: sizeScale, feather: false) else {
                return current
            }
            return blend(foreground: pixellated, over: current, mask: maskCI, extent: extent)
        }
    }

    private static func buildFeatheredOvalMask(
        extent: CGRect,
        targets: [FaceMaskTarget],
        sizeScale: Double,
        feather: Bool
    ) -> CIImage? {
        let mw = max(64, Int(min(extent.width, 512)))
        let mh = max(64, Int(CGFloat(mw) * (extent.height / max(1, extent.width))))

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

        // Flip to top-left UI coordinates so target.normalizedRect draws cleanly
        ctx.translateBy(x: 0, y: CGFloat(mh))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(gray: 1.0, alpha: 1.0)

        for target in targets {
            let r = target.normalizedRect
            let scaledW = r.width * CGFloat(sizeScale)
            let scaledH = r.height * CGFloat(sizeScale)
            let cx = r.midX * CGFloat(mw)
            let cy = r.midY * CGFloat(mh)
            let oval = CGRect(
                x: cx - (scaledW * CGFloat(mw)) * 0.5,
                y: cy - (scaledH * CGFloat(mh)) * 0.5,
                width: scaledW * CGFloat(mw),
                height: scaledH * CGFloat(mh)
            )
            ctx.fillEllipse(in: oval)
        }

        guard let maskCG = ctx.makeImage() else { return nil }
        let sx = extent.width / CGFloat(mw)
        let sy = extent.height / CGFloat(mh)
        var maskCI = CIImage(cgImage: maskCG).transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        if feather, let blur = CIFilter(name: "CIGaussianBlur") {
            let featherRadius = max(6.0, min(extent.width, extent.height) * 0.018)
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

        // 1. Exposure
        if abs(adj.exposure) > 0.01, let f = CIFilter(name: "CIExposureAdjust") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.exposure, forKey: kCIInputEVKey)
            if let out = f.outputImage { img = out }
        }

        // 2. Brightness, Contrast, Saturation
        if abs(adj.brightness) > 0.005 || abs(adj.contrast - 1.0) > 0.005 || abs(adj.saturation - 1.0) > 0.005,
           let f = CIFilter(name: "CIColorControls") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.brightness, forKey: kCIInputBrightnessKey)
            f.setValue(adj.contrast, forKey: kCIInputContrastKey)
            f.setValue(adj.saturation, forKey: kCIInputSaturationKey)
            if let out = f.outputImage { img = out }
        }

        // 3. Warmth & Tint
        if abs(adj.warmth) > 0.01 || abs(adj.tint) > 0.01,
           let f = CIFilter(name: "CITemperatureAndTint") {
            f.setValue(img, forKey: kCIInputImageKey)
            let tempShift = 6500.0 + adj.warmth * 2400.0
            let tintShift = adj.tint * 55.0
            f.setValue(CIVector(x: 6500.0, y: 0.0), forKey: "inputNeutral")
            f.setValue(CIVector(x: CGFloat(tempShift), y: CGFloat(tintShift)), forKey: "inputTargetNeutral")
            if let out = f.outputImage { img = out }
        }

        // 4. Vibrance
        if abs(adj.vibrance) > 0.01, let f = CIFilter(name: "CIVibrance") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.vibrance, forKey: "inputAmount")
            if let out = f.outputImage { img = out }
        }

        // 5. Sharpness
        if adj.sharpness > 0.01, let f = CIFilter(name: "CISharpenLuminance") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.sharpness, forKey: kCIInputSharpnessKey)
            if let out = f.outputImage { img = out }
        }

        // 6. Vignette
        if adj.vignette > 0.01, let f = CIFilter(name: "CIVignette") {
            f.setValue(img, forKey: kCIInputImageKey)
            f.setValue(adj.vignette, forKey: kCIInputIntensityKey)
            f.setValue(1.8, forKey: kCIInputRadiusKey)
            if let out = f.outputImage { img = out }
        }

        return img.cropped(to: extent)
    }

    // MARK: - Save Directly to iPhone Photo Library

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

    private static func downsampleForPreview(_ image: UIImage, maxSide: CGFloat) -> UIImage {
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
}
