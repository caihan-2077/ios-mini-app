import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

// MARK: - 参数

enum UpscaleMode: String, CaseIterable, Identifiable {
    case photo
    case line
    case soft
    case pixel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: return "照片"
        case .line: return "线稿 / 文字"
        case .soft: return "柔和"
        case .pixel: return "像素画"
        }
    }

    var hint: String {
        switch self {
        case .photo: return "线条更利，平坦区不动"
        case .line: return "笔画加深，适合漫画与截图文字"
        case .soft: return "轻锐化，放大后不刺眼"
        case .pixel: return "最近邻，保持硬边不糊"
        }
    }

    /// 对齐 upscale.py 的 PRESETS：sharpen / radius / clarity
    var preset: (sharpen: Double, radius: Double, clarity: Double) {
        switch self {
        case .photo: return (0.9, 1.0, 0.25)
        case .line: return (1.25, 0.9, 0.35)
        case .soft: return (0.45, 1.4, 0.12)
        case .pixel: return (0.0, 1.0, 0.0)
        }
    }
}

struct UpscaleSettings {
    var mode: UpscaleMode = .photo
    var scale: Double = 2
    var sharpen: Double = 0.9
    var clarity: Double = 0.25
    var radius: Double = 1.0
    var denoise: Double = 0

    static func make(mode: UpscaleMode, scale: Double, extraSharpen: Double, extraClarity: Double, denoise: Double) -> UpscaleSettings {
        let p = mode.preset
        return UpscaleSettings(mode: mode,
                               scale: scale,
                               sharpen: max(0, p.sharpen + extraSharpen),
                               clarity: max(0, p.clarity + extraClarity),
                               radius: p.radius,
                               denoise: denoise)
    }
}

// MARK: - 错误

enum UpscaleError: LocalizedError {
    case loadFailed
    case tooLarge(Int, Int)
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .loadFailed:
            return "这张图读不出来，可能格式不支持。"
        case let .tooLarge(w, h):
            let mp = Double(w * h) / 1_000_000
            return String(format: "输出会是 %d × %d（%.1f 百万像素），超出手机内存上限。把倍率调小一点再试。", w, h, mp)
        case .renderFailed:
            return "渲染失败，可能是内存不够。换个倍率或先用小图试试。"
        }
    }
}

// MARK: - 核心

/// 分块 Lanczos + 反锐化掩模。思路与 upscale.py 一致：
/// 先把源图切成带 margin 的小块，逐块放大并锐化，再把核心区域贴回目标画布，
/// 每块只贴自己那一份，因此不会出现接缝，峰值内存也压在单块级别。
final class Upscaler {
    /// 输出像素上限（RGBA 4 字节/像素，30MP ≈ 120 MB）
    static let maxOutputPixels = 30_000_000

    private let ciContext = CIContext()

    func upscale(_ image: UIImage,
                 settings: UpscaleSettings,
                 progress: @escaping (Double) -> Void) throws -> UIImage {
        let source = try uprightCGImage(from: image)
        let srcW = source.width
        let srcH = source.height
        guard srcW > 0, srcH > 0 else { throw UpscaleError.loadFailed }

        let scale = max(0.1, settings.scale)
        let destW = max(1, Int((Double(srcW) * scale).rounded()))
        let destH = max(1, Int((Double(srcH) * scale).rounded()))
        guard destW * destH <= Self.maxOutputPixels else {
            throw UpscaleError.tooLarge(destW, destH)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let canvas = CGContext(data: nil,
                                    width: destW,
                                    height: destH,
                                    bitsPerComponent: 8,
                                    bytesPerRow: 0,
                                    space: colorSpace,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw UpscaleError.renderFailed
        }
        canvas.setFillColor(UIColor.white.cgColor)
        canvas.fill(CGRect(x: 0, y: 0, width: destW, height: destH))
        canvas.interpolationQuality = settings.mode == .pixel ? .none : .high

        let tile = 512
        let margin = 24
        let cols = (destW + tile - 1) / tile
        let rows = (destH + tile - 1) / tile
        let total = max(1, cols * rows)
        var done = 0

        for ty in 0..<rows {
            for tx in 0..<cols {
                let x = tx * tile
                let y = ty * tile
                let tw = min(tile, destW - x)
                let th = min(tile, destH - y)

                let sx = max(0, Int(floor(Double(x - margin) / scale)))
                let sy = max(0, Int(floor(Double(y - margin) / scale)))
                let ex = min(srcW, Int(ceil(Double(x + tw + margin) / scale)))
                let ey = min(srcH, Int(ceil(Double(y + th + margin) / scale)))
                guard ex > sx, ey > sy,
                      let crop = source.cropping(to: CGRect(x: sx, y: sy, width: ex - sx, height: ey - sy)) else {
                    continue
                }

                let outW = max(1, Int((Double(ex - sx) * scale).rounded()))
                let outH = max(1, Int((Double(ey - sy) * scale).rounded()))
                let x0 = Int((Double(sx) * scale).rounded())
                let y0 = Int((Double(sy) * scale).rounded())

                // 像素画：最近邻直接画，不锐化
                if settings.mode == .pixel {
                    canvas.draw(crop, in: CGRect(x: x0, y: destH - y0 - outH, width: outW, height: outH))
                    done += 1
                    progress(Double(done) / Double(total))
                    continue
                }

                guard let processed = processTile(crop, outW: outW, outH: outH, settings: settings) else { continue }

                let cx = x - x0
                let cy = y - y0
                let pieceRect = CGRect(x: cx, y: cy, width: tw, height: th)
                if pieceRect.minX >= 0, pieceRect.minY >= 0,
                   pieceRect.maxX <= CGFloat(processed.width), pieceRect.maxY <= CGFloat(processed.height),
                   let piece = processed.cropping(to: pieceRect) {
                    canvas.draw(piece, in: CGRect(x: x, y: destH - y - th, width: tw, height: th))
                } else if let whole = processed.cropping(to: CGRect(x: 0, y: 0, width: processed.width, height: processed.height)) {
                    // 半径取整导致差 1px 时的兜底：整块按目标矩形缩放，宁可略糊也不留洞
                    canvas.draw(whole, in: CGRect(x: x0, y: destH - y0 - outH, width: outW, height: outH))
                }

                done += 1
                progress(Double(done) / Double(total))
            }
        }

        guard let cgOut = canvas.makeImage() else { throw UpscaleError.renderFailed }
        progress(1)
        return UIImage(cgImage: cgOut, scale: 1, orientation: .up)
    }

    // MARK: 单块滤镜链

    private func processTile(_ crop: CGImage, outW: Int, outH: Int, settings: UpscaleSettings) -> CGImage? {
        var image = CIImage(cgImage: crop)
        let w = image.extent.width
        let h = image.extent.height
        guard w > 0, h > 0 else { return nil }

        // 1) Lanczos4 放大
        let sx = CGFloat(outW) / w
        let sy = CGFloat(outH) / h
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = image
        lanczos.scale = Float(sx)
        lanczos.aspectRatio = Float(sy / sx)
        if let out = lanczos.outputImage { image = out }

        // 2) 预降噪
        if settings.denoise > 0 {
            let nr = CIFilter.noiseReduction()
            nr.inputImage = image
            nr.noiseLevel = Float(0.02 + 0.10 * min(1, settings.denoise))
            nr.sharpness = 0.3
            if let out = nr.outputImage { image = out }
        }

        // 3) 细节锐化（小半径）
        if settings.sharpen > 0 {
            image = unsharp(image, radius: settings.radius, intensity: settings.sharpen * 0.55)
        }

        // 4) Clarity（大半径低强度）
        if settings.clarity > 0 {
            image = unsharp(image, radius: max(2, settings.radius * 8), intensity: settings.clarity * 0.45)
        }

        // 5) line 模式：提一点对比，让笔画更实
        if settings.mode == .line {
            let cc = CIFilter.colorControls()
            cc.inputImage = image
            cc.contrast = 1.12
            cc.brightness = 0
            cc.saturation = 1
            if let out = cc.outputImage { image = out }
        }

        let rect = CGRect(x: 0, y: 0, width: CGFloat(outW), height: CGFloat(outH))
        return ciContext.createCGImage(image, from: rect)
    }

    private func unsharp(_ image: CIImage, radius: Double, intensity: Double) -> CIImage {
        let f = CIFilter.unsharpMask()
        f.inputImage = image
        f.radius = Float(max(0.1, radius))
        f.intensity = Float(max(0, intensity))
        return f.outputImage ?? image
    }

    // MARK: 方向归一

    private func uprightCGImage(from image: UIImage) throws -> CGImage {
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let size = image.size
        guard size.width >= 1, size.height >= 1 else { throw UpscaleError.loadFailed }
        let redrawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = redrawn.cgImage else { throw UpscaleError.loadFailed }
        return cg
    }
}
