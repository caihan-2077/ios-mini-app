import CoreGraphics
import CoreML
import Foundation

/// ESRGAN 引擎：522×522 定尺寸输入 + 512 图块 + 5px 边缘复制，逐块推理后拼回大图。
/// 模型是 hanxiao/real-esrgan-coreml 转好的 fp16 mlpackage（BSD-3 权重）。
final class ESRGANRunner {
    static let tile = 512
    static let pad = 5
    static let maxOutputSide = 4096

    func run(cg: CGImage,
             plan: SRPlan,
             progress: (Double, String) -> Void,
             isCancelled: () -> Bool) throws -> CGImage {

        let factor = plan.factor
        let modelName = factor == 2 ? "RealESRGAN_x2plus_522_fp16" : "RealESRGAN_x4plus_522_fp16"
        let side = Self.tile + Self.pad * 2

        progress(0.02, "加载模型…")
        let m = try ModelStore.shared.model(named: modelName, factor: factor, side: side)

        // 按内存预算校准输入尺寸（长边 = 上限 / factor），大图不会把 buffer 撑爆
        var source = cg
        if cg.width != plan.inputW || cg.height != plan.inputH {
            progress(0.05, "校准到 \(plan.inputW)×\(plan.inputH)…")
            guard let resized = ImageBridge.resized(cg, width: plan.inputW, height: plan.inputH) else {
                throw SRError.bufferFailed
            }
            source = resized
        }

        let w = plan.inputW
        let h = plan.inputH
        guard let src = ImageBridge.buffer(from: source) else { throw SRError.bufferFailed }
        // padded 只在取块期间需要，用完立刻放掉（1080p 约 8 MB，4K 约 33 MB）
        var paddedBox: RGBABuffer? = src.padded(by: Self.pad)
        guard paddedBox != nil else { throw SRError.bufferFailed }

        let ow = w * factor
        let oh = h * factor
        let out = RGBABuffer(width: ow, height: oh)

        let cols = (w + Self.tile - 1) / Self.tile
        let rows = (h + Self.tile - 1) / Self.tile
        let total = max(1, cols * rows)
        var done = 0
        let began = Date()

        for ty in stride(from: 0, to: h, by: Self.tile) {
            for tx in stride(from: 0, to: w, by: Self.tile) {
                if isCancelled() { throw SRError.cancelled }

                try autoreleasepool {
                    guard let padded = paddedBox else { throw SRError.bufferFailed }
                    let tileBuf = RGBABuffer(width: side, height: side)
                    let srcRowBytes = padded.width * 4
                    let dstRowBytes = side * 4
                    let maxRow = padded.height - 1
                    let srcX = min(tx, padded.width) * 4
                    // 关键：最后一个图块行/列会探出 padded 的边界。
                    // 之前这里无条件读 side 行 × dstRowBytes 字节，1080p 的
                    // 最后四块（ty=1024）会读到缓冲末尾之外约 3.5 MB —— 越界读，
                    // 有时踩到未映射页就是 SIGBUS/SIGSEGV，表现成「第一张好、第二张闪退」。
                    // 现在行号夹到 maxRow（等价于继续边缘复制），列也按剩余宽度截断。
                    let copyLen = max(0, min(dstRowBytes, padded.width * 4 - srcX))
                    for r in 0..<side {
                        let sy = min(ty + r, maxRow)
                        guard copyLen > 0 else { break }
                        memcpy(tileBuf.data + r * dstRowBytes,
                               padded.data + sy * srcRowBytes + srcX,
                               copyLen)
                    }

                    let output = try predict(model: m, tileBuffer: tileBuf)

                    let crop = Self.pad * factor
                    let outSide = m.side * factor
                    let planeStride = outSide * outSide
                    let coreW = min(Self.tile, w - tx) * factor
                    let coreH = min(Self.tile, h - ty) * factor
                    let reader = PlaneReader(output)

                    for r in 0..<coreH {
                        let srcBase = (crop + r) * outSide + crop
                        let dstBase = ((ty * factor + r) * ow + tx * factor) * 4
                        for x in 0..<coreW {
                            let i = srcBase + x
                            let o = dstBase + x * 4
                            out.data[o] = Self.u8(reader.get(i))
                            out.data[o + 1] = Self.u8(reader.get(planeStride + i))
                            out.data[o + 2] = Self.u8(reader.get(2 * planeStride + i))
                            out.data[o + 3] = 255
                        }
                    }
                }

                done += 1
                let elapsed = Date().timeIntervalSince(began)
                let perTile = elapsed / Double(done)
                let remain = perTile * Double(total - done)
                progress(0.05 + 0.9 * Double(done) / Double(total),
                         String(format: "图块 %d/%d · 剩余 %.0f s", done, total, remain))
            }
        }

        paddedBox = nil                     // 拼图前先把 padded 还给系统
        progress(0.97, "合成输出…")
        guard let big = out.makeCGImageTakingOwnership() else { throw SRError.bufferFailed }

        // 3× 走 4× 出图再缩、或 2× 出图再补 1.5×；2×/4× 时尺寸已经对
        if big.width != plan.outputW || big.height != plan.outputH {
            if let scaled = ImageBridge.resized(big, width: plan.outputW, height: plan.outputH) {
                return scaled
            }
        }
        return big
    }

    // MARK: - 推理

    /// 模型声明的 IO 是 Float16；万一某个版本要 Float32，这里会自动重试一次。
    private func predict(model m: SRModel, tileBuffer: RGBABuffer) throws -> MLMultiArray {
        var lastError: Error?
        for dtype in [MLMultiArrayDataType.float16, MLMultiArrayDataType.float32] {
            do {
                return try predictOnce(model: m, tileBuffer: tileBuffer, dtype: dtype)
            } catch let e as SRError {
                lastError = e
            } catch {
                lastError = SRError.predictionFailed(error.localizedDescription)
            }
        }
        throw lastError ?? SRError.predictionFailed("推理没有返回结果")
    }

    private func predictOnce(model m: SRModel,
                             tileBuffer: RGBABuffer,
                             dtype: MLMultiArrayDataType) throws -> MLMultiArray {
        let side = m.side
        let plane = side * side
        let shape: [NSNumber] = [1, 3, NSNumber(value: side), NSNumber(value: side)]

        let array: MLMultiArray
        do {
            array = try MLMultiArray(shape: shape, dataType: dtype)
        } catch {
            throw SRError.predictionFailed("建输入张量失败：\(error.localizedDescription)")
        }

        let src = tileBuffer.data
        let inv = Float(1.0 / 255.0)
        let count = plane * 3

        if dtype == .float16 {
            let dst = array.dataPointer.bindMemory(to: UInt16.self, capacity: count)
            for i in 0..<plane {
                let o = i * 4
                dst[i] = Float16(Float(src[o]) * inv).bitPattern
                dst[plane + i] = Float16(Float(src[o + 1]) * inv).bitPattern
                dst[2 * plane + i] = Float16(Float(src[o + 2]) * inv).bitPattern
            }
        } else {
            let dst = array.dataPointer.bindMemory(to: Float.self, capacity: count)
            for i in 0..<plane {
                let o = i * 4
                dst[i] = Float(src[o]) * inv
                dst[plane + i] = Float(src[o + 1]) * inv
                dst[2 * plane + i] = Float(src[o + 2]) * inv
            }
        }

        do {
            let provider = try MLDictionaryFeatureProvider(
                dictionary: [m.inputName: MLFeatureValue(multiArray: array)])
            let result = try m.model.prediction(from: provider)
            guard let ma = result.featureValue(for: m.outputName)?.multiArrayValue else {
                throw SRError.predictionFailed("输出为空")
            }
            return ma
        } catch let e as SRError {
            throw e
        } catch {
            throw SRError.predictionFailed(error.localizedDescription)
        }
    }

    @inline(__always)
    private static func u8(_ v: Float) -> UInt8 {
        if v <= 0 { return 0 }
        if v >= 1 { return 255 }
        return UInt8(v * 255 + 0.5)
    }
}

/// 输出张量可能是 float32 也可能是 float16，统一按 float 读。
private struct PlaneReader {
    private let f32: UnsafeMutablePointer<Float>?
    private let f16: UnsafeMutablePointer<UInt16>?

    init(_ array: MLMultiArray) {
        if array.dataType == .float32 {
            f32 = array.dataPointer.bindMemory(to: Float.self, capacity: array.count)
            f16 = nil
        } else {
            f32 = nil
            f16 = array.dataPointer.bindMemory(to: UInt16.self, capacity: array.count)
        }
    }

    @inline(__always)
    func get(_ index: Int) -> Float {
        if let p = f32 { return p[index] }
        if let p = f16 { return Float(Float16(bitPattern: p[index])) }
        return 0
    }
}
