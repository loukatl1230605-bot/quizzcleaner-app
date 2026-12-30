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

/// High-Quality On-Device Smart Object Removal Engine:
/// 1. Smart Tap Object Selection: Uses Apple iOS 17+ `VNGenerateForegroundInstanceMaskRequest`
///    for pixel-accurate subject cutouts, with an adaptive perceptual color+edge region grower fallback.
/// 2. Multi-Scale Coarse-to-Fine PatchMatch Content-Aware Texture Synthesis:
///    Clones REAL surrounding textures (grass blades, asphalt, sky gradients, walls, water)
///    with local lighting harmonization & full-resolution seamless boundary compositing —
///    avoiding the blurry gray smudges of naive inpainting!
enum SmartObjectRemover {

    // MARK: - 1. Smart One-Tap Object Detection

    static func detectObject(at normalizedPoint: CGPoint, in image: UIImage) async -> DetectedObjectMask? {
        let upImage = PhotoRankerService.normalizeOrientation(image)
        guard let cgImage = upImage.cgImage else { return nil }

        return await Task.detached(priority: .userInitiated) { () -> DetectedObjectMask? in
            // Path A: iOS 17+ Apple Neural Foreground Instance Masking (pixel-accurate object silhouette!)
            if #available(iOS 17.0, *) {
                if let neuralMask = detectViaNeuralInstanceMask(at: normalizedPoint, cgImage: cgImage) {
                    return neuralMask
                }
            }
            // Path B: Adaptive Local Color + Edge Region Grower (works on iOS 16 & non-foreground details like small mushrooms/specks)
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

        // Sample 5x5 neighborhood around tap point to find non-zero instance label
        var chosenLabel: UInt8 = 0
        outer: for radius in 0...3 {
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

        // Extract mask at clean 256px-class resolution for fast overlay & inpainting
        let scale = min(1.0, 280.0 / Double(max(mw, mh)))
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

        // Ignore if the mask accidentally swallowed > 55% of the entire photo
        let fraction = Double(count) / Double(outW * outH)
        guard count >= 12 && fraction < 0.55 else { return nil }

        return DetectedObjectMask(width: outW, height: outH, bytes: outBytes, matchedPixelsCount: count)
    }

    private static func detectViaAdaptiveColorRegion(at normalizedPoint: CGPoint, cgImage: CGImage) -> DetectedObjectMask? {
        let maxSide = 220.0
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

        // Seed average color in 5x5 patch around tap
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

                // Perceptually weighted RGB distance to seed & immediate neighbor
                let dSeed = sqrt(2.0 * pow(nr - sr, 2) + 4.0 * pow(ng - sg, 2) + 3.0 * pow(nb - sb, 2))
                let dStep = sqrt(2.0 * pow(nr - cr, 2) + 4.0 * pow(ng - cg, 2) + 3.0 * pow(nb - cb, 2))

                if dSeed < 118.0 && dStep < 52.0 {
                    visited[idx] = 1
                    mask[idx] = 255
                    matched += 1
                    queue.append((nx, ny))
                }
            }
        }

        // Morphological 2px dilation to include clean object edges
        let dilated = dilateMask(mask, w: w, h: h, radius: 2)
        return DetectedObjectMask(width: w, height: h, bytes: dilated, matchedPixelsCount: matched)
    }

    // MARK: - 2. Multi-Scale PatchMatch Content-Aware Object Removal

    static func removeObjects(
        from originalImage: UIImage,
        brushStrokes: [MaskBrushStroke],
        autoMasks: [DetectedObjectMask]
    ) async -> UIImage? {
        let upImage = PhotoRankerService.normalizeOrientation(originalImage)
        guard let fullCG = upImage.cgImage else { return nil }
        guard !brushStrokes.isEmpty || !autoMasks.isEmpty else { return upImage }

        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            // Working synthesis resolution (~420px max side: preserves crisp grass/ground texture while running in ~0.8s!)
            let workMaxSide = 420.0
            let fullW = fullCG.width
            let fullH = fullCG.height
            let scale = min(1.0, workMaxSide / Double(max(fullW, fullH)))
            let w = max(48, Int((Double(fullW) * scale).rounded()))
            let h = max(48, Int((Double(fullH) * scale).rounded()))

            // 1. Render downscaled RGB working image
            let workRGB = renderRGB(cgImage: fullCG, width: w, height: h)

            // 2. Rasterize user brush strokes + auto-detected masks onto working mask grid
            var rawMask = rasterizeCombinedMask(
                width: w,
                height: h,
                strokes: brushStrokes,
                autoMasks: autoMasks
            )

            // Verify there are actually masked pixels
            guard rawMask.contains(where: { $0 > 127 }) else { return upImage }

            // 3. Dilate mask by 3 working pixels so zero colored fringe halo from the removed object remains!
            rawMask = dilateMask(rawMask, w: w, h: h, radius: 3)

            // 4. Build 3-level Multi-Scale Pyramid (L0 = full work, L1 = 1/2, L2 = 1/4)
            let w1 = max(24, w / 2)
            let h1 = max(24, h / 2)
            let w2 = max(16, w1 / 2)
            let h2 = max(16, h1 / 2)

            let rgb1 = downsampleRGB(workRGB, srcW: w, srcH: h, dstW: w1, dstH: h1)
            let mask1 = downsampleMask(rawMask, srcW: w, srcH: h, dstW: w1, dstH: h1)

            let rgb2 = downsampleRGB(rgb1, srcW: w1, srcH: h1, dstW: w2, dstH: h2)
            let mask2 = downsampleMask(mask1, srcW: w1, srcH: h1, dstW: w2, dstH: h2)

            // 5. Coarse level L2: harmonic boundary initialization + PatchMatch synthesis
            var synth2 = harmonicInit(rgb: rgb2, mask: mask2, w: w2, h: h2, iterations: 22)
            synth2 = runPatchMatchLevel(
                rgb: synth2,
                mask: mask2,
                w: w2,
                h: h2,
                patchRadius: 2,
                emIterations: 4,
                crispFinalPass: false
            )

            // 6. Medium level L1: upscale L2 synthesis into hole + refine with PatchMatch
            var synth1 = blendUpscaledIntoHole(
                baseRGB: rgb1,
                mask: mask1,
                coarseRGB: synth2,
                coarseW: w2,
                coarseH: h2,
                w: w1,
                h: h1
            )
            synth1 = runPatchMatchLevel(
                rgb: synth1,
                mask: mask1,
                w: w1,
                h: h1,
                patchRadius: 3,
                emIterations: 4,
                crispFinalPass: false
            )

            // 7. Full working level L0: upscale L1 synthesis + crisp PatchMatch texture synthesis + luminance harmonization
            var synth0 = blendUpscaledIntoHole(
                baseRGB: workRGB,
                mask: rawMask,
                coarseRGB: synth1,
                coarseW: w1,
                coarseH: h1,
                w: w,
                h: h
            )
            synth0 = runPatchMatchLevel(
                rgb: synth0,
                mask: rawMask,
                w: w,
                h: h,
                patchRadius: 3,
                emIterations: 4,
                crispFinalPass: true
            )

            // Harmonize local boundary lighting so shadows/sunlight transition seamlessly
            synth0 = harmonizeBoundaryLighting(inpainted: synth0, original: workRGB, mask: rawMask, w: w, h: h)

            // 8. Composite ONLY the synthesized hole cleanly back onto the FULL-RESOLUTION original image!
            return compositeFullResolution(
                fullOriginal: fullCG,
                synthesizedWorkRGB: synth0,
                workMask: rawMask,
                workW: w,
                workH: h
            )
        }.value
    }

    // MARK: - Core PatchMatch Algorithm (Exemplar-Based Content-Aware Fill)

    private static func runPatchMatchLevel(
        rgb initialRGB: [UInt8],
        mask: [UInt8],
        w: Int,
        h: Int,
        patchRadius r: Int,
        emIterations: Int,
        crispFinalPass: Bool
    ) -> [UInt8] {
        var current = initialRGB
        let count = w * h

        // Collect all hole pixels & bounding box of hole
        var holePixels: [Int] = []
        holePixels.reserveCapacity(count / 4)
        var minHX = w, maxHX = 0, minHY = h, maxHY = 0

        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                if mask[idx] > 127 {
                    holePixels.append(idx)
                    if x < minHX { minHX = x }
                    if x > maxHX { maxHX = x }
                    if y < minHY { minHY = y }
                    if y > maxHY { maxHY = y }
                }
            }
        }
        guard !holePixels.isEmpty else { return current }

        // Valid source centers: entire (2r+1)x(2r+1) patch is OUTSIDE the mask
        var validSource = [UInt8](repeating: 0, count: count)
        var nearbySourcePool: [Int] = []
        var globalSourcePool: [Int] = []
        nearbySourcePool.reserveCapacity(count / 2)
        globalSourcePool.reserveCapacity(count)

        let searchMargin = max(36, Int(Double(max(w, h)) * 0.34))
        let sMinX = max(r, minHX - searchMargin)
        let sMaxX = min(w - 1 - r, maxHX + searchMargin)
        let sMinY = max(r, minHY - searchMargin)
        let sMaxY = min(h - 1 - r, maxHY + searchMargin)

        for y in r..<(h - r) {
            for x in r..<(w - r) {
                var clean = true
                outerCheck: for py in -r...r {
                    let row = (y + py) * w
                    for px in -r...r {
                        if mask[row + x + px] > 127 {
                            clean = false
                            break outerCheck
                        }
                    }
                }
                if clean {
                    let idx = y * w + x
                    validSource[idx] = 1
                    globalSourcePool.append(idx)
                    if x >= sMinX && x <= sMaxX && y >= sMinY && y <= sMaxY {
                        nearbySourcePool.append(idx)
                    }
                }
            }
        }

        let sourcePool = nearbySourcePool.count >= 40 ? nearbySourcePool : globalSourcePool
        guard !sourcePool.isEmpty else { return current }

        // Nearest-Neighbor Field (NNF) for every pixel in image
        var nnX = [Int](repeating: 0, count: count)
        var nnY = [Int](repeating: 0, count: count)
        var nnDist = [Int](repeating: Int.max, count: count)

        // Deterministic fast xorshift64 RNG (blazingly fast & thread-safe)
        var rngState: UInt64 = 0x9E3779B97F4A7C15
        @inline(__always)
        func nextRand() -> Int {
            rngState ^= rngState << 13
            rngState ^= rngState >> 7
            rngState ^= rngState << 17
            return Int(rngState & 0x7FFF_FFFF)
        }

        // Fast patch SSD distance comparing (2r+1)x(2r+1) around (tx,ty) vs valid source (sx,sy)
        // Gives 2x weight to known unmasked boundary pixels so edges & grass lines lock perfectly!
        @inline(__always)
        func patchDistance(tx: Int, ty: Int, sx: Int, sy: Int, bestSoFar: Int) -> Int {
            var dist = 0
            let step = r >= 3 ? 2 : 1
            for py in stride(from: -r, through: r, by: step) {
                let tRow = (ty + py) * w
                let sRow = (sy + py) * w
                for px in stride(from: -r, through: r, by: step) {
                    let tIdx = tRow + (tx + px)
                    let sIdx = sRow + (sx + px)
                    let tOff = tIdx * 3
                    let sOff = sIdx * 3
                    let dr = Int(current[tOff]) - Int(current[sOff])
                    let dg = Int(current[tOff + 1]) - Int(current[sOff + 1])
                    let db = Int(current[tOff + 2]) - Int(current[sOff + 2])
                    let weight = mask[tIdx] <= 127 ? 2 : 1
                    dist += (dr * dr + dg * dg + db * db) * weight
                    if dist >= bestSoFar { return dist }
                }
            }
            return dist
        }

        // Initialize NNF for all pixels (outside hole points to self; inside hole picks best of 8 random valid sources)
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * w + x
                if mask[idx] <= 127 {
                    nnX[idx] = x
                    nnY[idx] = y
                    nnDist[idx] = 0
                } else {
                    let pick = sourcePool[nextRand() % sourcePool.count]
                    nnX[idx] = pick % w
                    nnY[idx] = pick / w
                }
            }
        }

        // Bounding region of pixels whose patches touch the hole
        let pMinX = max(r, minHX - r)
        let pMaxX = min(w - 1 - r, maxHX + r)
        let pMinY = max(r, minHY - r)
        let pMaxY = min(h - 1 - r, maxHY + r)

        // Pre-identify active patch centers (those overlapping the hole)
        var activeCenters: [(Int, Int)] = []
        activeCenters.reserveCapacity((pMaxX - pMinX + 1) * (pMaxY - pMinY + 1))
        for y in pMinY...pMaxY {
            for x in pMinX...pMaxX {
                if mask[y * w + x] > 127 {
                    activeCenters.append((x, y))
                }
            }
        }

        // EM Loop: Alternate PatchMatch Search + Texture Reconstruction Voting
        for emIter in 0..<emIterations {
            // Recompute NNF distances against updated canvas
            for (tx, ty) in activeCenters {
                let idx = ty * w + tx
                nnDist[idx] = patchDistance(tx: tx, ty: ty, sx: nnX[idx], sy: nnY[idx], bestSoFar: Int.max)
            }

            // 3 PatchMatch Propagation + Random Search sweeps
            for sweep in 0..<3 {
                let forward = (sweep & 1) == 0
                let ordered = forward ? activeCenters : Array(activeCenters.reversed())
                let stepDir = forward ? -1 : 1

                for (tx, ty) in ordered {
                    let idx = ty * w + tx
                    var bestX = nnX[idx]
                    var bestY = nnY[idx]
                    var bestD = nnDist[idx]

                    // 1. Propagation from horizontal neighbor
                    let nx = tx + stepDir
                    if nx >= r && nx < w - r {
                        let nIdx = ty * w + nx
                        let candX = nnX[nIdx] - stepDir
                        let candY = nnY[nIdx]
                        if candX >= r && candX < w - r && candY >= r && candY < h - r && validSource[candY * w + candX] != 0 {
                            let d = patchDistance(tx: tx, ty: ty, sx: candX, sy: candY, bestSoFar: bestD)
                            if d < bestD {
                                bestD = d; bestX = candX; bestY = candY
                            }
                        }
                    }

                    // 2. Propagation from vertical neighbor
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

                    // 3. Random Search in exponentially shrinking window around current best
                    var radiusWin = max(w, h) / 3
                    while radiusWin >= 3 {
                        let rx = bestX + (nextRand() % (2 * radiusWin + 1)) - radiusWin
                        let ry = bestY + (nextRand() % (2 * radiusWin + 1)) - radiusWin
                        if rx >= r && rx < w - r && ry >= r && ry < h - r && validSource[ry * w + rx] != 0 {
                            let d = patchDistance(tx: tx, ty: ty, sx: rx, sy: ry, bestSoFar: bestD)
                            if d < bestD {
                                bestD = d; bestX = rx; bestY = ry
                            }
                        }
                        radiusWin /= 2
                    }

                    // Also test 1 direct sample from nearbySourcePool to prevent getting trapped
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

            // Texture Reconstruction via Distance-Weighted Patch Voting
            let isFinalSharpPass = crispFinalPass && (emIter == emIterations - 1)
            var nextRGB = current

            for (tx, ty) in activeCenters {
                let idx = ty * w + tx
                let directSX = nnX[idx]
                let directSY = nnY[idx]

                if isFinalSharpPass {
                    // Crisp texture pass: 60% direct best-matching real exemplar + 40% tight-neighborhood vote
                    // Preserves real grass blades, stone grain, and fabric crispness instead of softening into blur!
                    var sumR = 0.0, sumG = 0.0, sumB = 0.0, wSum = 0.0
                    let voteR = min(2, r)
                    for oy in -voteR...voteR {
                        for ox in -voteR...voteR {
                            let cx = tx + ox
                            let cy = ty + oy
                            guard cx >= r && cx < w - r && cy >= r && cy < h - r else { continue }
                            let cIdx = cy * w + cx
                            let sx = nnX[cIdx] - ox
                            let sy = nnY[cIdx] - oy
                            guard sx >= 0 && sx < w && sy >= 0 && sy < h else { continue }
                            let sIdx = sy * w + sx
                            guard mask[sIdx] <= 127 else { continue }
                            let weight = 1.0 / (1.0 + Double(nnDist[cIdx]) / 3200.0)
                            let sOff = sIdx * 3
                            sumR += Double(initialRGB[sOff]) * weight
                            sumG += Double(initialRGB[sOff + 1]) * weight
                            sumB += Double(initialRGB[sOff + 2]) * weight
                            wSum += weight
                        }
                    }

                    let dOff = (directSY * w + directSX) * 3
                    let bestR = Double(initialRGB[dOff])
                    let bestG = Double(initialRGB[dOff + 1])
                    let bestB = Double(initialRGB[dOff + 2])

                    let outOff = idx * 3
                    if wSum > 0 {
                        let voteRVal = sumR / wSum
                        let voteGVal = sumG / wSum
                        let voteBVal = sumB / wSum
                        nextRGB[outOff]     = UInt8(max(0, min(255, Int((bestR * 0.58 + voteRVal * 0.42).rounded()))))
                        nextRGB[outOff + 1] = UInt8(max(0, min(255, Int((bestG * 0.58 + voteGVal * 0.42).rounded()))))
                        nextRGB[outOff + 2] = UInt8(max(0, min(255, Int((bestB * 0.58 + voteBVal * 0.42).rounded()))))
                    } else {
                        nextRGB[outOff]     = UInt8(bestR)
                        nextRGB[outOff + 1] = UInt8(bestG)
                        nextRGB[outOff + 2] = UInt8(bestB)
                    }
                } else {
                    // Standard EM weighted voting across overlapping patches
                    var sumR = 0.0, sumG = 0.0, sumB = 0.0, wSum = 0.0
                    let voteR = min(2, r)
                    for oy in -voteR...voteR {
                        for ox in -voteR...voteR {
                            let cx = tx + ox
                            let cy = ty + oy
                            guard cx >= r && cx < w - r && cy >= r && cy < h - r else { continue }
                            let cIdx = cy * w + cx
                            let sx = nnX[cIdx] - ox
                            let sy = nnY[cIdx] - oy
                            guard sx >= 0 && sx < w && sy >= 0 && sy < h else { continue }
                            let sIdx = sy * w + sx
                            guard mask[sIdx] <= 127 else { continue }
                            let weight = 1.0 / (1.0 + Double(nnDist[cIdx]) / 6000.0)
                            let sOff = sIdx * 3
                            sumR += Double(initialRGB[sOff]) * weight
                            sumG += Double(initialRGB[sOff + 1]) * weight
                            sumB += Double(initialRGB[sOff + 2]) * weight
                            wSum += weight
                        }
                    }

                    if wSum > 0 {
                        let outOff = idx * 3
                        nextRGB[outOff]     = UInt8(max(0, min(255, Int((sumR / wSum).rounded()))))
                        nextRGB[outOff + 1] = UInt8(max(0, min(255, Int((sumG / wSum).rounded()))))
                        nextRGB[outOff + 2] = UInt8(max(0, min(255, Int((sumB / wSum).rounded()))))
                    }
                }
            }

            current = nextRGB
        }

        return current
    }

    // MARK: - Boundary Lighting Harmonization (Eliminates Patch Seams!)

    private static func harmonizeBoundaryLighting(
        inpainted: [UInt8],
        original: [UInt8],
        mask: [UInt8],
        w: Int,
        h: Int
    ) -> [UInt8] {
        // Compute subtle residual color mismatch along the 1-px outer boundary ring and diffuse smoothly inward
        var diffR = [Double](repeating: 0, count: w * h)
        var diffG = [Double](repeating: 0, count: w * h)
        var diffB = [Double](repeating: 0, count: w * h)
        var isBoundary = [UInt8](repeating: 0, count: w * h)

        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let idx = y * w + x
                guard mask[idx] <= 127 else { continue }
                // Check if adjacent to a masked pixel
                if mask[idx - 1] > 127 || mask[idx + 1] > 127 || mask[idx - w] > 127 || mask[idx + w] > 127 {
                    isBoundary[idx] = 1
                    // Average of adjacent masked synthesized pixels vs this real boundary pixel
                    var sR = 0.0, sG = 0.0, sB = 0.0, c = 0.0
                    for nIdx in [idx - 1, idx + 1, idx - w, idx + w] where mask[nIdx] > 127 {
                        sR += Double(inpainted[nIdx * 3])
                        sG += Double(inpainted[nIdx * 3 + 1])
                        sB += Double(inpainted[nIdx * 3 + 2])
                        c += 1
                    }
                    if c > 0 {
                        let oOff = idx * 3
                        diffR[idx] = max(-24, min(24, Double(original[oOff]) - (sR / c)))
                        diffG[idx] = max(-24, min(24, Double(original[oOff + 1]) - (sG / c)))
                        diffB[idx] = max(-24, min(24, Double(original[oOff + 2]) - (sB / c)))
                    }
                }
            }
        }

        // Diffuse smooth lighting adjustment inward across masked region (12 Jacobi sweeps)
        for _ in 0..<12 {
            var nextR = diffR
            var nextG = diffG
            var nextB = diffB
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let idx = y * w + x
                    guard mask[idx] > 127 else { continue }
                    nextR[idx] = (diffR[idx - 1] + diffR[idx + 1] + diffR[idx - w] + diffR[idx + w]) * 0.25
                    nextG[idx] = (diffG[idx - 1] + diffG[idx + 1] + diffG[idx - w] + diffG[idx + w]) * 0.25
                    nextB[idx] = (diffB[idx - 1] + diffB[idx + 1] + diffB[idx - w] + diffB[idx + w]) * 0.25
                }
            }
            diffR = nextR; diffG = nextG; diffB = nextB
        }

        var result = inpainted
        for idx in 0..<(w * h) where mask[idx] > 127 {
            let off = idx * 3
            result[off]     = UInt8(max(0, min(255, Int((Double(inpainted[off])     + diffR[idx] * 0.65).rounded()))))
            result[off + 1] = UInt8(max(0, min(255, Int((Double(inpainted[off + 1]) + diffG[idx] * 0.65).rounded()))))
            result[off + 2] = UInt8(max(0, min(255, Int((Double(inpainted[off + 2]) + diffB[idx] * 0.65).rounded()))))
        }
        return result
    }

    // MARK: - Harmonic Coarse Initialization

    private static func harmonicInit(rgb: [UInt8], mask: [UInt8], w: Int, h: Int, iterations: Int) -> [UInt8] {
        var cur = rgb.map { Double($0) }
        var known = mask.map { $0 <= 127 }

        // Seed masked pixels cleanly inward in onion-peel rings first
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

        // Smooth harmonic relaxation inside hole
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

    // MARK: - Rasterization, Pyramid & Full-Res Compositing Helpers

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

        // 1. Copy auto-detected object masks first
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

        // 2. Render brush & eraser strokes via CoreGraphics for smooth anti-aliased capsules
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

            // Flip Y so normalized top-left UIImage coordinates match CGContext buffer row 0 = top!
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

    private static func dilateMask(_ mask: [UInt8], w: Int, h: Int, radius: Int) -> [UInt8] {
        guard radius > 0 else { return mask }
        // Fast separable box-dilation (horizontal then vertical)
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

    /// Composites ONLY the synthesized hole cleanly with a tight 2px feathered edge onto the full-res original!
    private static func compositeFullResolution(
        fullOriginal: CGImage,
        synthesizedWorkRGB: [UInt8],
        workMask: [UInt8],
        workW: Int,
        workH: Int
    ) -> UIImage? {
        // Soften outer mask edge by 2px so transition into full-res photo is invisible
        var softAlpha = [UInt8](repeating: 0, count: workW * workH)
        for y in 0..<workH {
            for x in 0..<workW {
                var sum = 0
                var c = 0
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0 && ny < workH else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0 && nx < workW else { continue }
                        sum += Int(workMask[ny * workW + nx])
                        c += 1
                    }
                }
                softAlpha[y * workW + x] = UInt8(sum / max(1, c))
            }
        }

        // Build RGBA overlay CGImage where unmasked pixels are alpha=0 and masked pixels carry the synthesized RGB
        var overlayRGBA = [UInt8](repeating: 0, count: workW * workH * 4)
        for i in 0..<(workW * workH) {
            let a = softAlpha[i]
            if a > 0 {
                let af = Double(a) / 255.0
                // Premultiplied alpha for CGImageAlphaInfo.premultipliedLast
                overlayRGBA[i * 4]     = UInt8(Double(synthesizedWorkRGB[i * 3]) * af)
                overlayRGBA[i * 4 + 1] = UInt8(Double(synthesizedWorkRGB[i * 3 + 1]) * af)
                overlayRGBA[i * 4 + 2] = UInt8(Double(synthesizedWorkRGB[i * 3 + 2]) * af)
                overlayRGBA[i * 4 + 3] = a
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
            UIImage(cgImage: patchCG).draw(in: fullRect)
        }
    }
}
