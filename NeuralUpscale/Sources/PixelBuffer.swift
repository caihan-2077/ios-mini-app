import CoreGraphics
import Foundation
import UIKit

/// 极简的 RGBA8 像素缓冲（行 0 = 图像顶部），所有引擎都在这个格式上进出，
/// 避免 CGImage / CIImage / MTLTexture 三套坐标系来回翻转。
final class RGBABuffer {
    let width: Int
    let height: Int
    private(set) var data: UnsafeMutablePointer<UInt8>
    private var transferred = false
    var bytes: Int { width * height * 4 }

    init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
        let count = self.width * self.height * 4
        data = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        data.initialize(repeating: 255, count: count)
    }

    deinit {
        if !transferred { data.deallocate() }
    }

    func makeCGImage() -> CGImage? {
        let count = bytes
        let payload = Data(bytes: data, count: count)
        guard let provider = CGDataProvider(data: payload as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return CGImage(width: width,
                       height: height,
                       bitsPerComponent: 8,
                       bitsPerPixel: 32,
                       bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: info,
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    /// 零拷贝交给 CGImage：所有权转移给 CGDataProvider，编码/缩放完由它 free。
    /// 大图（8192² = 268 MB）这样能省掉一整份拷贝。
    func makeCGImageTakingOwnership() -> CGImage? {
        guard !transferred else { return nil }
        transferred = true
        let owner = BufferOwner(pointer: data, count: bytes)
        let info = Unmanaged.passRetained(owner).toOpaque()
        guard let provider = CGDataProvider(dataInfo: info,
                                            data: data,
                                            size: bytes,
                                            releaseData: { info, _, _ in
                                                guard let info else { return }
                                                Unmanaged<BufferOwner>.fromOpaque(info).release()
                                            }) else {
            return nil
        }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return CGImage(width: width,
                       height: height,
                       bitsPerComponent: 8,
                       bitsPerPixel: 32,
                       bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: bitmapInfo,
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    /// 顶部/底部/左右各扩 pad 像素，边缘复制。图块提取只要按行 memcpy。
    func padded(by pad: Int) -> RGBABuffer {
        let pw = width + pad * 2
        let ph = height + pad * 2
        let out = RGBABuffer(width: pw, height: ph)
        let rowBytes = width * 4
        for y in 0..<ph {
            let sy = min(max(y - pad, 0), height - 1)
            let dstBase = out.data + y * pw * 4
            // 左边缘
            let leftPix = data + sy * rowBytes
            for i in 0..<pad * 4 { dstBase[i] = leftPix[i % 4] }
            // 主体
            memcpy(dstBase + pad * 4, leftPix, rowBytes)
            // 右边缘
            let rightSrc = leftPix + (width - 1) * 4
            for i in 0..<pad * 4 { dstBase[(pad * 4) + rowBytes + i] = rightSrc[i % 4] }
        }
        return out
    }
}

enum ImageBridge {
    /// UIImage（含 EXIF 方向）→ 直立 CGImage
    static func upright(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let flat = renderer.image { _ in
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return flat.cgImage
    }

    /// 直立 CGImage → RGBA8 缓冲（透明区域铺白）
    static func buffer(from cg: CGImage) -> RGBABuffer? {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        let buf = RGBABuffer(width: w, height: h)
        guard let ctx = CGContext(data: buf.data,
                                  width: w,
                                  height: h,
                                  bitsPerComponent: 8,
                                  bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }

    /// 高质量缩放（Lanczos），用于 3× 的收尾与超大图的前置降采样
    static func resized(_ cg: CGImage, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let ci = CIImage(cgImage: cg)
        let sx = CGFloat(width) / CGFloat(cg.width)
        let sy = CGFloat(height) / CGFloat(cg.height)
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        // 复用同一个 CIContext：以前每次缩放都新建一个（各自带 GPU 队列与缓存，
        // 几十 MB 起步），连续处理两张图时内存会一层层叠上去。
        return sharedCIContext.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])
}

/// 持有像素内存，CGDataProvider 释放时触发 dealloc。
private final class BufferOwner {
    private let pointer: UnsafeMutablePointer<UInt8>
    private let count: Int

    init(pointer: UnsafeMutablePointer<UInt8>, count: Int) {
        self.pointer = pointer
        self.count = count
    }

    deinit {
        pointer.deallocate()
        _ = count
    }
}
