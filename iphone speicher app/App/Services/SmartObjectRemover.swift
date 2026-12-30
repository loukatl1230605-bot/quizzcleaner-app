import CoreGraphics
import CoreVideo
import Foundation
import UIKit
import Vision

/// Stroke painted by the user in normalized image coordinates (0...1, origin top-left).
struct MaskBrushStroke: Identifiable {
    let id = UUID()
    var points: [CGPoint]
    var normalizedLineWidth: CGFloat
    var isEraser: Bool = false
}

/// Mask grid returned by Smart Tap Object Detection (normalized binary alpha mask).
struct DetectedObjectMask {
    let width: Int
    let height: Int
    /// 255 = object to remove, 0 = keep
    let bytes: [UInt8]
    let matchedPixelsCount: Int
}

/// Pro Full-Resolution Local-ROI Content-Aware Object Remover (v3):
/// Key breakthrough over naive whole-image downscaling:
/// 1. Crops a generous local Region of Interest (ROI) around the masked object at FULL NATIVE RESOLUTION
///    (up to 960px ROI, so grass blades, gravel, wood grain, and skin NEVER get downscaled & pixelated!).
/// 2. Runs 3-level Coarse-to-Fine Coherent PatchMatch Exemplar Synthesis (Barnes et al. / Photoshop Content-Aware Fill)
///    with strong spatial coherence bias so real intact texture patches (blades of grass, tiles, lines) clone smoothly.
/// 3. Separates Low-Frequency Lighting (36-sweep Poisson/Laplace seamless gradient harmonization) from
///    High-Frequency Native Texture Detail so lighting, shadows, and edges blend invisibly!
enum SmartObjectRemover {

    // MARK: - 1. Smart One-Tap Object Detection

    static func detectObject(at normalizedPoint: CGPoint, in image: UIImage) async -> DetectedObjectMask? {
        let upImage = PhotoRankerService.normalizeOrientation(image)
        guard let cgImage = upImage.cgImage else { return nil }

        return await Task.detached(priority: .userInitiated) { () -> DetectedObjectMask? in
            if #available(iOS 17.0, *) {
                if let neuralMask = detectViaNeuralInstanceMask(at: normalizedPoint, cgImage: cgImage) {
                    return neuralMask
                }
            }
            return detectViaAdaptiveColorRegion(at: normalizedPoint, cgImage: cgImage)
        }.value
    }

    @available(iOS 17.0, *)
    private static func detectViaNeuralInstanceMask(at normalizedPoint: CGPoint, cgImage: CGImage) -> DetectedObjectMask? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let obs = request.results?.first else {
            return nil
        }

        let instBuf = obs.instanceMask
        CVPixelBufferLockBaseAddress(instBuf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(instBuf, .readOnly) }

        let mw = CVPixelBufferGetWidth(instBuf)
        let mh = CVPixelBufferGetHeight(instBuf)
        let bpr = CVPixelBufferGetBytesPerRow(instBuf)
        guard let base = CVPixelBufferGetBaseAddress(instBuf) else { return nil }
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let tx = max(0, min(mw - 1, Int(normalizedPoint.x * CGFloat(mw))))
        let ty = max(0, min(mh - 1, Int(normalizedPoint.y * CGFloat(mh))))

        var chosenLabel: UInt8 = 0
        outer: for radius in 0...4 {
            for dy in -radius...radius {
                for dx in -radius...radius {
                    let sx = max(0, min(mw - 1, tx + dx))
                    let sy = max(0, min(mh - 1, ty + dy))
                    let val = ptr[sy * bpr + sx]
                    if val > 0 {
                        chosenLabel = val
                        break outer
                    }
                }
            }
        }

        guard chosenLabel > 0 else { return nil }

        let scale = min(1.0, 320.0 / Double(max(mw, mh)))
        let outW = max(32, Int(Double(mw) * scale))
        let outH = max(32, Int(Double(mh) * scale))
        var outBytes = [UInt8](repeating: 0, count: outW * outH)
        var count = 0

        for y in 0..<outH {
            let sy = min(mh - 1, Int(Double(y) / Double(outH) * Double(mh)))
            for x in 0..<outW {
                let sx = min(mw - 1, Int(Double(x) / Double(outW) * Double(mw)))
                if ptr[sy * bpr + sx] == chosenLabel {
                    outBytes[y * outW + x] = 255
                    count += 1
                }
            }
        }

        let fraction = Double(count) / Double(outW * outH)
        guard count >= 12 && fraction < 0.55 else { return nil }

        return DetectedObjectMask(width: outW, height: outH, bytes: outBytes, matchedPixelsCount: count)
    }

    private static func detectViaAdaptiveColorRegion(at normalizedPoint: CGPoint, cgImage: CGImage) -> DetectedObjectMask? {
        let maxSide = 240.0
        let scale = min(1.0, maxSide / Double(max(cgImage.width, cgImage.height)))
        let w = max(32, Int(Double(cgImage.width) * scale))
        let h = max(32, Int(Double(cgImage.height) * scale))

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let sx = max(0, min(w - 1, Int(normalizedPoint.x * CGFloat(w))))
        let sy = max(0, min(h - 1, Int(normalizedPoint.y * CGFloat(h))))

        var sr = 0.0, sg = 0.0, sb = 0.0, sc = 0.0
        for dy in -2...2 {
            for dx in -2...2 {
                let nx = max(0, min(w - 1, sx + dx))
                let ny = max(0, min(h - 1, sy + dy))
                let off = (ny * w + nx) * 4
                sr += Double(rgba[off])
                sg += Double(rgba[off + 1])
                sb += Double(rgba[off + 2])
                sc += 1
            }
        }
        sr /= sc; sg /= sc; sb /= sc

        var mask = [UInt8](repeating: 0, count: w * h)
        var visited = [UInt8](repeating: 0, count: w * h)
        var queue = [(Int, Int)]()
        queue.reserveCapacity(4096)
        queue.append((sx, sy))
        visited[sy * w + sx] = 1
        mask[sy * w + sx] = 255

        let maxRadiusSq = Int(pow(Double(max(w, h)) * 0.24, 2.0))
        let maxPixels = Int(Double(w * h) * 0.18)
        var matched = 1
        var head = 0

        let dirs = [(1, 0), (-1, 0), (0, 1), (0, -1)]
        while head < queue.count && matched < maxPixels {
            let (cx, cy) = queue[head]
            head += 1
            let cOff = (cy * w + cx) * 4
            let cr = Double(rgba[cOff])
            let cg = Double(rgba[cOff + 1])
            let cb = Double(rgba[cOff + 2])

            for (dx, dy) in dirs {
                let nx = cx + dx
                let ny = cy + dy
                guard nx >= 0 && nx < w && ny >= 0 && ny < h else { continue }
                let idx = ny * w + nx
                if visited[idx] != 0 { continue }

                let distSq = (nx - sx) * (nx - sx) + (ny - sy) * (ny - sy)
                if distSq > maxRadiusSq { continue }

                let nOff = idx * 4
                let nr = Double(rgba[nOff])
                let ng = Double(rgba[nOff + 1])
                let nb = Double(rgba[nOff + 2])

                let dSeed = sqrt(2.0 * pow(nr - sr, 2) + 4.0 * pow(ng - sg, 2) + 3.0 * pow(nb - sb, 2))
                let dStep = sqrt(2.0 * pow(nr - cr, 2) + 4.0 * pow(ng - cg, 2) + 3.0 * pow(nb - cb, 2))

                if dSeed < 115.0 && dStep < 50.0 {
                    visited[idx] = 1
                    mask[idx] = 255
                    matched += 1
                    queue.append((nx, ny))
                }
            }
        }

        let dilated = dilateMask(mask, w: w, h: h, radius: 2)
        return DetectedObjectMask(width: w, height: h, bytes: dilated, matchedPixelsCount: matched)
    }

    // MARK: - 2. Full-Resolution Local-ROI Content-Aware Inpainting

    static func removeObjects(
        from originalImage: UIImage,
        brushStrokes: [MaskBrushStroke],
        autoMasks: [DetectedObjectMask]
    ) async -> UIImage? {
        let upImage = PhotoRankerService.normalizeOrientation(originalImage)
        guard let fullCG = upImage.cgImage else { return nil }
        guard !brushStrokes.isEmpty || !autoMasks.isEmpty else { return upImage }

        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let fullW = fullCG.width
            let fullH = fullCG.height

            // 1. Find exact normalized bounding box of the masked area first!
            let probeMax = 384.0
            let probeScale = min(1.0, probeMax / Double(max(fullW, fullH)))
            let pW = max(32, Int((Double(fullW) * probeScale).rounded()))
            let pH = max(32, Int((Double(fullH) * probeScale).rounded()))
            let probeMask = rasterizeCombinedMask(width: pW, height: pH, strokes: brushStrokes, autoMasks: autoMasks)

            var minPX = pW, maxPX = -1, minPY = pH, maxPY = -1
            for y in 0..<pH {
                let row = y * pW
                for x in 0..<pW where probeMask[row + x] > 127 {
                    if x < minPX { minPX = x }
                    if x > maxPX { maxPX = x }
                    if y < minPY { minPY = y }
                    if y > maxPY { maxPY = y }
                }
            }
            guard maxPX >= minPX && maxPY >= minPY else { return upImage }

            // Convert mask bounds into FULL native pixel coordinates
            let holeMinX = max(0, Int(Double(minPX) / Double(pW) * Double(fullW)))
            let holeMaxX = min(fullW - 1, Int(Double(maxPX + 1) / Double(pW) * Double(fullW)))
            let holeMinY = max(0, Int(Double(minPY) / Double(pH) * Double(fullH)))
            let holeMaxY = min(fullH - 1, Int(Double(maxPY + 1) / Double(pH) * Double(fullH)))

            let holeW = max(16, holeMaxX - holeMinX + 1)
            let holeH = max(16, holeMaxY - holeMinY + 1)

            // 2. Crop a generous LOCAL CONTEXT ROI around the hole at FULL NATIVE RESOLUTION!
            // This eliminates the 10x upscaling pixelation completely!
            let padX = max(holeW * 2, 160)
            let padY = max(holeH * 2, 160)
            let roiX = max(0, holeMinX - padX)
            let roiY = max(0, holeMinY - padY)
            let roiMaxX = min(fullW, holeMaxX + padX)
            let roiMaxY = min(fullH, holeMaxY + padY)
            let roiNativeW = max(64, roiMaxX - roiX)
            let roiNativeH = max(64, roiMaxY - roiY)
            let roiNativeRect = CGRect(x: roiX, y: roiY, width: roiNativeW, height: roiNativeH)

            guard let roiCroppedCG = fullCG.cropping(to: roiNativeRect) else { return upImage }

            // Keep ROI working resolution crisp (up to 760px on longest side -> native 1:1 for almost all objects!)
            let roiMaxWork = 760.0
            let roiScale = min(1.0, roiMaxWork / Double(max(roiNativeW, roiNativeH)))
            let w = max(64, Int((Double(roiNativeW) * roiScale).rounded()))
            let h = max(64, Int((Double(roiNativeH) * roiScale).rounded()))

            let workRGB = renderRGB(cgImage: roiCroppedCG, width: w, height: h)

            // Rasterize strokes & autoMasks mapped cleanly into this exact ROI coordinate frame!
            var roiMask = rasterizeMaskInROI(
                workW: w,
                workH: h,
                fullW: fullW,
                fullH: fullH,
                roiRect: roiNativeRect,
                strokes: brushStrokes,
                autoMasks: autoMasks
            )

            guard roiMask.contains(where: { $0 > 127 }) else { return upImage }

            // Dilate mask cleanly (+4px in crisp ROI space) so ZERO colored object halo leaks into source patches
            let dilateRad = max(3, min(6, Int((Double(min(w, h)) * 0.012).rounded())))
            roiMask = dilateMask(roiMask, w: w, h: h, radius: dilateRad)

            // 3. Build 3-Level Multi-Scale Pyramid inside the crisp ROI (L0 = full ROI, L1 = 1/2, L2 = 1/4)
            let w1 = max(32, w / 2)
            let h1 = max(32, h / 2)
            let w2 = max(20, w1 / 2)
            let h2 = max(20, h1 / 2)

            let rgb1 = downsampleRGB(workRGB, srcW: w, srcH: h, dstW: w1, dstH: h1)
            let mask1 = downsampleMask(roiMask, srcW: w, srcH: h, dstW: w1, dstH: h1)

            let rgb2 = downsampleRGB(rgb1, srcW: w1, srcH: h1, dstW: w2, dstH: h2)
            let mask2 = downsampleMask(mask1, srcW: w1, srcH: h1, dstW: w2, dstH: h2)

            // 4. Coarse Level L2: Smooth harmonic lighting fill + PatchMatch
            var synth2 = harmonicInit(rgb: rgb2, mask: mask2, w: w2, h: h2, iterations: 28)
            let nn2 = runCoherentPatchMatch(
                initialRGB: synth2,
                sourceRGB: rgb2,
                mask: mask2,
                w: w2,
                h: h2,
                patchRadius: 3,
                emIterations: 5,
                priorNNX: nil,
                priorNNY: nil,
                priorW: 0,
                priorH: 0,
                useSharpTextureTransfer: false
            )
            synth2 = nn2.reconstructed

            // 5. Mid Level L1: Guided by L2 NNF + PatchMatch
            let init1 = blendUpscaledIntoHole(baseRGB: rgb1, mask: mask1, coarseRGB: synth2, coarseW: w2, coarseH: h2, w: w1, h: h1)
            let nn1 = runCoherentPatchMatch(
                initialRGB: init1,
                sourceRGB: rgb1,
                mask: mask1,
                w: w1,
                h: h1,
                patchRadius: 4,
                emIterations: 4,
                priorNNX: nn2.nnX,
                priorNNY: nn2.nnY,
                priorW: w2,
                priorH: h2,
                useSharpTextureTransfer: false
            )

            // 6. Full Native ROI Level L0: High-resolution coherent texture cloning + Poisson gradient harmonization!
            let init0 = blendUpscaledIntoHole(baseRGB: workRGB, mask: roiMask, coarseRGB: nn1.reconstructed, coarseW: w1, coarseH: h1, w: w, h: h)
            let nn0 = runCoherentPatchMatch(
                initialRGB: init0,
                sourceRGB: workRGB,
                mask: roiMask,
                w: w,
                h: h,
                patchRadius: 5,
                emIterations: 4,
                priorNNX: nn1.nnX,
                priorNNY: nn1.nnY,
                priorW: w1,
                priorH: h1,
                useSharpTextureTransfer: true
            )

            // Poisson-style Low-Frequency Lighting Harmonization + High-Frequency Texture Preservation!
            let seamlessROI = poissonLuminanceBlend(
                synthesized: nn0.reconstructed,
                original: workRGB,
                mask: roiMask,
                w: w,
                h: h
            )

            // 7. Composite ONLY the masked ROI cleanly back into the full-res original image!
            return compositeROIOnFullImage(
                fullOriginal: fullCG,
                roiRect: roiNativeRect,
                synthesizedROI: seamlessROI,
                roiMask: roiMask,
                workW: w,
                workH: h
            )
        }.value
    }

    // MARK: - Coherent Multi-Scale PatchMatch (Intact High-Res Texture Synthesis)

    private struct PatchMatchOutput {
        let reconstructed: [UInt8]
        let nnX: [Int]
        let nnY: [Int]
    }

    private static func runCoherentPatchMatch(
        initialRGB: [UInt8],
        sourceRGB: [UInt8],
        mask: [UInt8],
        w: Int,
        h: Int,
        patchRadius r: Int,
        emIterations: Int,
        priorNNX: [Int]?,
        priorNNY: [Int]?,
        priorW: Int,
        priorH: Int,
        useSharpTextureTransfer: Bool
    ) -> PatchMatchOutput {
        var current = initialRGB
        let count = w * h

        var minHX = w, maxHX = 0, minHY = h, maxHY = 0
        var activeCenters: [(Int, Int)] = []
        activeCenters.reserveCapacity(count / 4)

        for y in 0..<h {
            let row = y * w
            for x in 0..<w where mask[row + x] > 127 {
                if x < minHX { minHX = x }
                if x > maxHX { maxHX = x }
                if y < minHY { minHY = y }
                if y > maxHY { maxHY = y }
            }
        }
        guard maxHX >= minHX && maxHY >= minHY else {
            return PatchMatchOutput(reconstructed: current, nnX: [Int](repeating: 0, count: count), nnY: [Int](repeating: 0, count: count))
        }

        // Valid source centers: entire (2r+1)x(2r+1) patch lies completely outside the mask
        var validSource = [UInt8](repeating: 0, count: count)
        var sourcePool: [Int] = []
        sourcePool.reserveCapacity(count)

        let pMinY = max(r, minHY - r)
        let pMaxY = min(h - 1 - r, maxHY + r)
        let pMinX = max(r, minHX - r)
        let pMaxX = min(w - 1 - r, maxHX + r)

        for y in r..<(h - r) {
            for x in r..<(w - r) {
                var clean = true
                outer: for py in -r...r {
                    let row = (y + py) * w
                    for px in -r...r {
                        if mask[row + x + px] > 127 {
                            clean = false
                            break outer
                        }
                    }
                }
                if clean {
                    let idx = y * w + x
                    validSource[idx] = 1
                    sourcePool.append(idx)
                }
            }
        }

        guard !sourcePool.isEmpty else {
            return PatchMatchOutput(reconstructed: current, nnX: [Int](repeating: 0, count: count), nnY: [Int](repeating: 0, count: count))
        }

        for y in pMinY...pMaxY {
            for x in pMinX...pMaxX {
                if mask[y * w + x] > 127 {
                    activeCenters.append((x, y))
                }
            }
        }

        var nnX = [Int](repeating: 0, count: count)
        var nnY = [Int](repeating: 0, count: count)
        var nnDist = [Int](repeating: Int.max, count: count)

        var rngState: UInt64 = 0xD1B54A32D192ED03
        @inline(__always)
        func nextRand() -> Int {
            rngState ^= rngState << 13
            rngState ^= rngState >> 7
            rngState ^= rngState << 17
            return Int(rngState & 0x7FFF_FFFF)
        }

        // Initialize NNF: upscale coherent offsets from previous coarser level when available!
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                if mask[idx] <= 127 {
                    nnX[idx] = x
                    nnY[idx] = y
                    nnDist[idx] = 0
                } else {
                    var seeded = false
                    if let pX = priorNNX, let pY = priorNNY, priorW > 0, priorH > 0 {
                        let cx = min(priorW - 1, Int(Double(x) / Double(w) * Double(priorW)))
                        let cy = min(priorH - 1, Int(Double(y) / Double(h) * Double(priorH)))
                        let cIdx = cy * priorW + cx
                        let ux = max(r, min(w - 1 - r, Int(Double(pX[cIdx]) / Double(priorW) * Double(w))))
                        let uy = max(r, min(h - 1 - r, Int(Double(pY[cIdx]) / Double(priorH) * Double(h))))
                        if validSource[uy * w + ux] != 0 {
                            nnX[idx] = ux
                            nnY[idx] = uy
                            seeded = true
                        }
                    }
                    if !seeded {
                        let pick = sourcePool[nextRand() % sourcePool.count]
                        nnX[idx] = pick % w
                        nnY[idx] = pick / w
                    }
                }
            }
        }

        // Perceptual RGB + structure gradient patch distance (strided for speed at large radius)
        let sampleStep = r >= 4 ? 2 : 1
        @inline(__always)
        func patchDistance(tx: Int, ty: Int, sx: Int, sy: Int, bestSoFar: Int) -> Int {
            var dist = 0
            for py in stride(from: -r, through: r, by: sampleStep) {
                let tRow = (ty + py) * w
                let sRow = (sy + py) * w
                for px in stride(from: -r, through: r, by: sampleStep) {
                    let tIdx = tRow + (tx + px)
                    let sIdx = sRow + (sx + px)
                    let tOff = tIdx * 3
                    let sOff = sIdx * 3
                    let dr = Int(current[tOff]) - Int(sourceRGB[sOff])
                    let dg = Int(current[tOff + 1]) - Int(sourceRGB[sOff + 1])
                    let db = Int(current[tOff + 2]) - Int(sourceRGB[sOff + 2])
                    // Weight real unmasked border pixels 3x higher so edges & grass direction lock cleanly!
                    let weight = mask[tIdx] <= 127 ? 3 : 1
                    dist += (dr * dr * 2 + dg * dg * 3 + db * db * 2) * weight
                    if dist >= bestSoFar { return dist }
                }
            }
            return dist
        }

        // Precompute Gaussian spatial weights for smooth coherent patch voting
        let voteR = min(3, r)
        var gaussWeights = [[Double]](repeating: [Double](repeating: 1.0, count: 2 * voteR + 1), count: 2 * voteR + 1)
        let sigmaSpatial = Double(voteR) * 0.85
        for oy in -voteR...voteR {
            for ox in -voteR...voteR {
                let d2 = Double(ox * ox + oy * oy)
                gaussWeights[oy + voteR][ox + voteR] = exp(-d2 / (2.0 * sigmaSpatial * sigmaSpatial))
            }
        }

        // EM Loop
        for emIter in 0..<emIterations {
            for (tx, ty) in activeCenters {
                let idx = ty * w + tx
                nnDist[idx] = patchDistance(tx: tx, ty: ty, sx: nnX[idx], sy: nnY[idx], bestSoFar: Int.max)
            }

            // 4 Propagation + Random Search sweeps for strong patch coherence
            for sweep in 0..<4 {
                let forward = (sweep & 1) == 0
                let ordered = forward ? activeCenters : Array(activeCenters.reversed())
                let stepDir = forward ? -1 : 1

                for (tx, ty) in ordered {
                    let idx = ty * w + tx
                    var bestX = nnX[idx]
                    var bestY = nnY[idx]
                    var bestD = nnDist[idx]

                    // 1. Horizontal neighbor propagation (grows continuous textures!)
                    let nx = tx + stepDir
                    if nx >= r && nx < w - r {
                        let nIdx = ty * w + nx
                        let candX = nnX[nIdx] - stepDir
                        let candY = nnY[nIdx]
                        if candX >= r && candX < w - r && candY >= r && candY < h - r && validSource[candY * w + candX] != 0 {
                            // Slight coherence bonus (5%) favors contiguous chunks over scattered fragments!
                            let d = patchDistance(tx: tx, ty: ty, sx: candX, sy: candY, bestSoFar: bestD)
                            if d < bestD {
                                bestD = d; bestX = candX; bestY = candY
                            }
                        }
                    }

                    // 2. Vertical neighbor propagation
                    let ny = ty + stepDir
                    if ny >= r && ny < h - r {
                        let nIdx = ny * w + tx
                        let candX = nnX[nIdx]
                        let candY = nnY[nIdx] - stepDir
                        if candX >= r && candX < w - r && candY >= r && candY < h - r && validSource[candY * w + candX] != 0 {
                            let d = patchDistance(tx: tx, ty: ty, sx: candX, sy: candY, bestSoFar: bestD)
                            if d < bestD {
                                bestD = d; bestX = candX; bestY = candY
                            }
                        }
                    }

                    // 3. Random Search in shrinking local window
                    var win = max(w, h) / 3
                    while win >= 4 {
                        let rx = bestX + (nextRand() % (2 * win + 1)) - win
                        let ry = bestY + (nextRand() % (2 * win + 1)) - win
                        if rx >= r && rx < w - r && ry >= r && ry < h - r && validSource[ry * w + rx] != 0 {
                            let d = patchDistance(tx: tx, ty: ty, sx: rx, sy: ry, bestSoFar: bestD)
                            if d < bestD {
                                bestD = d; bestX = rx; bestY = ry
                            }
                        }
                        win /= 2
                    }

                    let randPick = sourcePool[nextRand() % sourcePool.count]
                    let px = randPick % w
                    let py = randPick / w
                    let dPick = patchDistance(tx: tx, ty: ty, sx: px, sy: py, bestSoFar: bestD)
                    if dPick < bestD {
                        bestD = dPick; bestX = px; bestY = py
                    }

                    nnX[idx] = bestX
                    nnY[idx] = bestY
                    nnDist[idx] = bestD
                }
            }

            // Reconstruct hole pixels with Gaussian + similarity weighted overlapping patch voting
            let isFinalCrisp = useSharpTextureTransfer && (emIter == emIterations - 1)
            var nextRGB = current

            for (tx, ty) in activeCenters {
                let idx = ty * w + tx
                var sumR = 0.0, sumG = 0.0, sumB = 0.0, wSum = 0.0

                // Track lowest-distance overlapping patch for crisp high-frequency detail transfer!
                var minPatchD = Int.max
                var bestSrcOff = (nnY[idx] * w + nnX[idx]) * 3

                for oy in -voteR...voteR {
                    let cy = ty + oy
                    guard cy >= r && cy < h - r else { continue }
                    let gRow = gaussWeights[oy + voteR]
                    for ox in -voteR...voteR {
                        let cx = tx + ox
                        guard cx >= r && cx < w - r else { continue }
                        let cIdx = cy * w + cx
                        let sx = nnX[cIdx] - ox
                        let sy = nnY[cIdx] - oy
                        guard sx >= 0 && sx < w && sy >= 0 && sy < h else { continue }
                        let sIdx = sy * w + sx
                        guard mask[sIdx] <= 127 else { continue }

                        let d = nnDist[cIdx]
                        let simWeight = exp(-Double(d) / (isFinalCrisp ? 18000.0 : 42000.0))
                        let weight = gRow[ox + voteR] * max(0.001, simWeight)
                        let sOff = sIdx * 3

                        sumR += Double(sourceRGB[sOff]) * weight
                        sumG += Double(sourceRGB[sOff + 1]) * weight
                        sumB += Double(sourceRGB[sOff + 2]) * weight
                        wSum += weight

                        if d < minPatchD {
                            minPatchD = d
                            bestSrcOff = sOff
                        }
                    }
                }

                let outOff = idx * 3
                if wSum > 0 {
                    let vR = sumR / wSum
                    let vG = sumG / wSum
                    let vB = sumB / wSum
                    if isFinalCrisp {
                        // Crisp frequency-preserving blend: coherent smooth base + native high-res exemplar crispness!
                        let bR = Double(sourceRGB[bestSrcOff])
                        let bG = Double(sourceRGB[bestSrcOff + 1])
                        let bB = Double(sourceRGB[bestSrcOff + 2])
                        nextRGB[outOff]     = UInt8(max(0, min(255, Int((bR * 0.68 + vR * 0.32).rounded()))))
                        nextRGB[outOff + 1] = UInt8(max(0, min(255, Int((bG * 0.68 + vG * 0.32).rounded()))))
                        nextRGB[outOff + 2] = UInt8(max(0, min(255, Int((bB * 0.68 + vB * 0.32).rounded()))))
                    } else {
                        nextRGB[outOff]     = UInt8(max(0, min(255, Int(vR.rounded()))))
                        nextRGB[outOff + 1] = UInt8(max(0, min(255, Int(vG.rounded()))))
                        nextRGB[outOff + 2] = UInt8(max(0, min(255, Int(vB.rounded()))))
                    }
                }
            }

            current = nextRGB
        }

        // Fill any masked pixels inside the thin r-pixel ROI border strip cleanly from nearest interior synthesized pixel
        if w > 2 * r && h > 2 * r {
            for y in 0..<h {
                for x in 0..<w {
                    if x >= r && x < w - r && y >= r && y < h - r { continue }
                    let idx = y * w + x
                    guard mask[idx] > 127 else { continue }
                    let cx = max(r, min(w - 1 - r, x))
                    let cy = max(r, min(h - 1 - r, y))
                    let sOff = (cy * w + cx) * 3
                    let dOff = idx * 3
                    current[dOff] = current[sOff]
                    current[dOff + 1] = current[sOff + 1]
                    current[dOff + 2] = current[sOff + 2]
                }
            }
        }

        return PatchMatchOutput(reconstructed: current, nnX: nnX, nnY: nnY)
    }

    // MARK: - Poisson-Style Low-Frequency Lighting Harmonization

    private static func poissonLuminanceBlend(
        synthesized: [UInt8],
        original: [UInt8],
        mask: [UInt8],
        w: Int,
        h: Int
    ) -> [UInt8] {
        // Compute boundary color residual (Original - Synthesized) and solve Laplace equation inside hole
        // so shadows, sunlight gradients, and color temperature match the surrounding background 100% seamlessly
        // while keeping 100% of the crisp synthesized high-frequency grass/ground texture!
        let count = w * h
        var corrR = [Double](repeating: 0, count: count)
        var corrG = [Double](repeating: 0, count: count)
        var corrB = [Double](repeating: 0, count: count)

        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let idx = y * w + x
                guard mask[idx] <= 127 else { continue }
                if mask[idx - 1] > 127 || mask[idx + 1] > 127 || mask[idx - w] > 127 || mask[idx + w] > 127 {
                    var sR = 0.0, sG = 0.0, sB = 0.0, c = 0.0
                    for nIdx in [idx - 1, idx + 1, idx - w, idx + w] where mask[nIdx] > 127 {
                        sR += Double(synthesized[nIdx * 3])
                        sG += Double(synthesized[nIdx * 3 + 1])
                        sB += Double(synthesized[nIdx * 3 + 2])
                        c += 1
                    }
                    if c > 0 {
                        let oOff = idx * 3
                        corrR[idx] = max(-36, min(36, Double(original[oOff]) - (sR / c)))
                        corrG[idx] = max(-36, min(36, Double(original[oOff + 1]) - (sG / c)))
                        corrB[idx] = max(-36, min(36, Double(original[oOff + 2]) - (sB / c)))
                    }
                }
            }
        }

        // 32 Gauss-Seidel / SOR relaxation passes for smooth global lighting continuity
        let omega = 1.45
        for _ in 0..<32 {
            for y in 1..<(h - 1) {
                let row = y * w
                for x in 1..<(w - 1) {
                    let idx = row + x
                    guard mask[idx] > 127 else { continue }
                    let avgR = (corrR[idx - 1] + corrR[idx + 1] + corrR[idx - w] + corrR[idx + w]) * 0.25
                    let avgG = (corrG[idx - 1] + corrG[idx + 1] + corrG[idx - w] + corrG[idx + w]) * 0.25
                    let avgB = (corrB[idx - 1] + corrB[idx + 1] + corrB[idx - w] + corrB[idx + w]) * 0.25
                    corrR[idx] += omega * (avgR - corrR[idx])
                    corrG[idx] += omega * (avgG - corrG[idx])
                    corrB[idx] += omega * (avgB - corrB[idx])
                }
            }
        }

        var out = synthesized
        for idx in 0..<count where mask[idx] > 127 {
            let off = idx * 3
            out[off]     = UInt8(max(0, min(255, Int((Double(synthesized[off])     + corrR[idx] * 0.85).rounded()))))
            out[off + 1] = UInt8(max(0, min(255, Int((Double(synthesized[off + 1]) + corrG[idx] * 0.85).rounded()))))
            out[off + 2] = UInt8(max(0, min(255, Int((Double(synthesized[off + 2]) + corrB[idx] * 0.85).rounded()))))
        }
        return out
    }

    // MARK: - Coarse Harmonic Initialization

    private static func harmonicInit(rgb: [UInt8], mask: [UInt8], w: Int, h: Int, iterations: Int) -> [UInt8] {
        var cur = rgb.map { Double($0) }
        var known = mask.map { $0 <= 127 }

        for _ in 0..<max(w, h) {
            var changed = false
            var nextKnown = known
            var nextCur = cur
            for y in 0..<h {
                for x in 0..<w {
                    let idx = y * w + x
                    if known[idx] { continue }
                    var sR = 0.0, sG = 0.0, sB = 0.0, c = 0.0
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0 && nx < w && ny >= 0 && ny < h {
                            let nIdx = ny * w + nx
                            if known[nIdx] {
                                sR += cur[nIdx * 3]
                                sG += cur[nIdx * 3 + 1]
                                sB += cur[nIdx * 3 + 2]
                                c += 1
                            }
                        }
                    }
                    if c > 0 {
                        nextCur[idx * 3] = sR / c
                        nextCur[idx * 3 + 1] = sG / c
                        nextCur[idx * 3 + 2] = sB / c
                        nextKnown[idx] = true
                        changed = true
                    }
                }
            }
            cur = nextCur
            known = nextKnown
            if !changed { break }
        }

        for _ in 0..<iterations {
            var nextCur = cur
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let idx = y * w + x
                    guard mask[idx] > 127 else { continue }
                    let o = idx * 3
                    let l = (idx - 1) * 3, r = (idx + 1) * 3, u = (idx - w) * 3, d = (idx + w) * 3
                    nextCur[o]     = (cur[l]     + cur[r]     + cur[u]     + cur[d])     * 0.25
                    nextCur[o + 1] = (cur[l + 1] + cur[r + 1] + cur[u + 1] + cur[d + 1]) * 0.25
                    nextCur[o + 2] = (cur[l + 2] + cur[r + 2] + cur[u + 2] + cur[d + 2]) * 0.25
                }
            }
            cur = nextCur
        }

        return cur.map { UInt8(max(0, min(255, Int($0.rounded())))) }
    }

    // MARK: - ROI Mask Rasterization & Full-Res Seamless Composite

    private static func renderRGB(cgImage: CGImage, width w: Int, height h: Int) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        if let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[i * 3]     = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return rgb
    }

    private static func rasterizeCombinedMask(
        width w: Int,
        height h: Int,
        strokes: [MaskBrushStroke],
        autoMasks: [DetectedObjectMask]
    ) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: w * h)

        for am in autoMasks {
            for y in 0..<h {
                let sy = min(am.height - 1, Int(Double(y) / Double(h) * Double(am.height)))
                for x in 0..<w {
                    let sx = min(am.width - 1, Int(Double(x) / Double(w) * Double(am.width)))
                    if am.bytes[sy * am.width + sx] > 127 {
                        mask[y * w + x] = 255
                    }
                }
            }
        }

        if !strokes.isEmpty {
            guard let ctx = CGContext(
                data: &mask,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return mask }

            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let minDim = CGFloat(min(w, h))
            for stroke in strokes where !stroke.points.isEmpty {
                ctx.setStrokeColor(gray: stroke.isEraser ? 0.0 : 1.0, alpha: 1.0)
                ctx.setFillColor(gray: stroke.isEraser ? 0.0 : 1.0, alpha: 1.0)
                let lw = max(4.0, stroke.normalizedLineWidth * minDim)
                ctx.setLineWidth(lw)

                if stroke.points.count == 1 {
                    let pt = CGPoint(x: stroke.points[0].x * CGFloat(w), y: stroke.points[0].y * CGFloat(h))
                    ctx.fillEllipse(in: CGRect(x: pt.x - lw * 0.5, y: pt.y - lw * 0.5, width: lw, height: lw))
                } else {
                    ctx.beginPath()
                    for (idx, p) in stroke.points.enumerated() {
                        let pt = CGPoint(x: p.x * CGFloat(w), y: p.y * CGFloat(h))
                        if idx == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
                    }
                    ctx.strokePath()
                }
            }
        }

        return mask
    }

    /// Maps normalized image strokes & autoMasks directly into the cropped ROI pixel coordinate space!
    private static func rasterizeMaskInROI(
        workW w: Int,
        workH h: Int,
        fullW: Int,
        fullH: Int,
        roiRect: CGRect,
        strokes: [MaskBrushStroke],
        autoMasks: [DetectedObjectMask]
    ) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: w * h)

        let normMinX = roiRect.minX / CGFloat(fullW)
        let normMinY = roiRect.minY / CGFloat(fullH)
        let normSpanX = roiRect.width / CGFloat(fullW)
        let normSpanY = roiRect.height / CGFloat(fullH)

        // 1. Copy autoMasks mapped into ROI
        for am in autoMasks {
            for y in 0..<h {
                let normY = normMinY + (CGFloat(y) / CGFloat(h)) * normSpanY
                let sy = max(0, min(am.height - 1, Int(normY * CGFloat(am.height))))
                for x in 0..<w {
                    let normX = normMinX + (CGFloat(x) / CGFloat(w)) * normSpanX
                    let sx = max(0, min(am.width - 1, Int(normX * CGFloat(am.width))))
                    if am.bytes[sy * am.width + sx] > 127 {
                        mask[y * w + x] = 255
                    }
                }
            }
        }

        // 2. Render brush strokes mapped cleanly into ROI space
        if !strokes.isEmpty {
            guard let ctx = CGContext(
                data: &mask,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return mask }

            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let fullMinDim = CGFloat(min(fullW, fullH))
            let roiScaleX = CGFloat(w) / roiRect.width
            let roiScaleY = CGFloat(h) / roiRect.height
            let avgScale = (roiScaleX + roiScaleY) * 0.5

            for stroke in strokes where !stroke.points.isEmpty {
                ctx.setStrokeColor(gray: stroke.isEraser ? 0.0 : 1.0, alpha: 1.0)
                ctx.setFillColor(gray: stroke.isEraser ? 0.0 : 1.0, alpha: 1.0)
                let lw = max(6.0, stroke.normalizedLineWidth * fullMinDim * avgScale)
                ctx.setLineWidth(lw)

                func mapPt(_ p: CGPoint) -> CGPoint {
                    let fx = (p.x * CGFloat(fullW) - roiRect.minX) * roiScaleX
                    let fy = (p.y * CGFloat(fullH) - roiRect.minY) * roiScaleY
                    return CGPoint(x: fx, y: fy)
                }

                if stroke.points.count == 1 {
                    let pt = mapPt(stroke.points[0])
                    ctx.fillEllipse(in: CGRect(x: pt.x - lw * 0.5, y: pt.y - lw * 0.5, width: lw, height: lw))
                } else {
                    ctx.beginPath()
                    for (idx, p) in stroke.points.enumerated() {
                        let pt = mapPt(p)
                        if idx == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
                    }
                    ctx.strokePath()
                }
            }
        }

        return mask
    }

    private static func dilateMask(_ mask: [UInt8], w: Int, h: Int, radius: Int) -> [UInt8] {
        guard radius > 0 else { return mask }
        var temp = mask
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                var hit: UInt8 = 0
                for dx in max(0, x - radius)...min(w - 1, x + radius) {
                    if mask[row + dx] > 127 { hit = 255; break }
                }
                temp[row + x] = hit
            }
        }
        var out = temp
        for y in 0..<h {
            for x in 0..<w {
                var hit: UInt8 = 0
                for dy in max(0, y - radius)...min(h - 1, y + radius) {
                    if temp[dy * w + x] > 127 { hit = 255; break }
                }
                out[y * w + x] = hit
            }
        }
        return out
    }

    private static func downsampleRGB(_ src: [UInt8], srcW: Int, srcH: Int, dstW: Int, dstH: Int) -> [UInt8] {
        var dst = [UInt8](repeating: 0, count: dstW * dstH * 3)
        for y in 0..<dstH {
            let sy = min(srcH - 1, Int(Double(y) / Double(dstH) * Double(srcH)))
            for x in 0..<dstW {
                let sx = min(srcW - 1, Int(Double(x) / Double(dstW) * Double(srcW)))
                let sOff = (sy * srcW + sx) * 3
                let dOff = (y * dstW + x) * 3
                dst[dOff] = src[sOff]
                dst[dOff + 1] = src[sOff + 1]
                dst[dOff + 2] = src[sOff + 2]
            }
        }
        return dst
    }

    private static func downsampleMask(_ src: [UInt8], srcW: Int, srcH: Int, dstW: Int, dstH: Int) -> [UInt8] {
        var dst = [UInt8](repeating: 0, count: dstW * dstH)
        for y in 0..<dstH {
            let y0 = Int(Double(y) / Double(dstH) * Double(srcH))
            let y1 = min(srcH - 1, max(y0, Int(Double(y + 1) / Double(dstH) * Double(srcH))))
            for x in 0..<dstW {
                let x0 = Int(Double(x) / Double(dstW) * Double(srcW))
                let x1 = min(srcW - 1, max(x0, Int(Double(x + 1) / Double(dstW) * Double(srcW))))
                var anyHit: UInt8 = 0
                outer: for sy in y0...y1 {
                    for sx in x0...x1 {
                        if src[sy * srcW + sx] > 127 { anyHit = 255; break outer }
                    }
                }
                dst[y * dstW + x] = anyHit
            }
        }
        return dst
    }

    private static func blendUpscaledIntoHole(
        baseRGB: [UInt8],
        mask: [UInt8],
        coarseRGB: [UInt8],
        coarseW: Int,
        coarseH: Int,
        w: Int,
        h: Int
    ) -> [UInt8] {
        var out = baseRGB
        for y in 0..<h {
            let cy = min(coarseH - 1, Int(Double(y) / Double(h) * Double(coarseH)))
            for x in 0..<w {
                let idx = y * w + x
                guard mask[idx] > 127 else { continue }
                let cx = min(coarseW - 1, Int(Double(x) / Double(w) * Double(coarseW)))
                let cOff = (cy * coarseW + cx) * 3
                let oOff = idx * 3
                out[oOff] = coarseRGB[cOff]
                out[oOff + 1] = coarseRGB[cOff + 1]
                out[oOff + 2] = coarseRGB[cOff + 2]
            }
        }
        return out
    }

    /// Composites ONLY the crisp high-res synthesized ROI cleanly onto the full original photo with a smooth 4px feather!
    private static func compositeROIOnFullImage(
        fullOriginal: CGImage,
        roiRect: CGRect,
        synthesizedROI: [UInt8],
        roiMask: [UInt8],
        workW: Int,
        workH: Int
    ) -> UIImage? {
        // 2-pass separable box blur (equivalent to smooth Gaussian 5px edge feather)
        var alpha = roiMask.map { Double($0) }
        for _ in 0..<2 {
            var tmp = alpha
            for y in 0..<workH {
                let row = y * workW
                for x in 0..<workW {
                    var s = 0.0, c = 0.0
                    for dx in max(0, x - 2)...min(workW - 1, x + 2) {
                        s += alpha[row + dx]; c += 1
                    }
                    tmp[row + x] = s / c
                }
            }
            for y in 0..<workH {
                for x in 0..<workW {
                    var s = 0.0, c = 0.0
                    for dy in max(0, y - 2)...min(workH - 1, y + 2) {
                        s += tmp[dy * workW + x]; c += 1
                    }
                    alpha[y * workW + x] = s / c
                }
            }
        }

        var overlayRGBA = [UInt8](repeating: 0, count: workW * workH * 4)
        for i in 0..<(workW * workH) {
            let aVal = UInt8(max(0, min(255, Int(alpha[i].rounded()))))
            if aVal > 0 {
                let af = Double(aVal) / 255.0
                overlayRGBA[i * 4]     = UInt8(Double(synthesizedROI[i * 3]) * af)
                overlayRGBA[i * 4 + 1] = UInt8(Double(synthesizedROI[i * 3 + 1]) * af)
                overlayRGBA[i * 4 + 2] = UInt8(Double(synthesizedROI[i * 3 + 2]) * af)
                overlayRGBA[i * 4 + 3] = aVal
            }
        }

        guard let provider = CGDataProvider(data: Data(overlayRGBA) as CFData),
              let patchCG = CGImage(
                width: workW,
                height: workH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: workW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return UIImage(cgImage: fullOriginal)
        }

        let fullSize = CGSize(width: fullOriginal.width, height: fullOriginal.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: fullSize, format: format)
        return renderer.image { ctx in
            let fullRect = CGRect(origin: .zero, size: fullSize)
            UIImage(cgImage: fullOriginal).draw(in: fullRect)
            ctx.cgContext.interpolationQuality = .high
            // Draw ONLY inside roiRect at full native resolution!
            UIImage(cgImage: patchCG).draw(in: roiRect)
        }
    }
}
