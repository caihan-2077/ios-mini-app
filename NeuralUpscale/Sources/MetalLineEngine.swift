import CoreGraphics
import Foundation
import Metal

/// C 引擎：Anime4K 的线条链（DoG 去模糊 + 线条加深）跑在 Metal 上，
/// 几何放大用 Core Image 的 Lanczos。动画/线稿档，毫秒级，不吃内存。
final class MetalLineEngine {
    static let shared = MetalLineEngine()

    private let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private var pipeline: MTLComputePipelineState?

    private init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        if let device,
           let library = device.makeDefaultLibrary(),
           let function = library.makeFunction(name: "sr_line_enhance") {
            pipeline = try? device.makeComputePipelineState(function: function)
        }
    }

    var available: Bool { pipeline != nil && queue != nil }

    func run(cg: CGImage,
             plan: SRPlan,
             deblur: Double,
             darken: Double,
             progress: (Double, String) -> Void,
             isCancelled: () -> Bool) throws -> CGImage {

        guard available else { throw SRError.predictionFailed("Metal 管线没有建起来") }
        if isCancelled() { throw SRError.cancelled }

        var base = cg
        if cg.width != plan.inputW || cg.height != plan.inputH {
            progress(0.08, "校准到 \(plan.inputW)×\(plan.inputH)…")
            guard let resized = ImageBridge.resized(cg, width: plan.inputW, height: plan.inputH) else {
                throw SRError.bufferFailed
            }
            base = resized
        }

        progress(0.2, "Lanczos 放大到 \(plan.outputW)×\(plan.outputH)…")
        guard let upscaled = ImageBridge.resized(base, width: plan.outputW, height: plan.outputH) else {
            throw SRError.bufferFailed
        }
        if isCancelled() { throw SRError.cancelled }

        progress(0.55, "线条强化（Metal）…")
        guard let buffer = ImageBridge.buffer(from: upscaled) else { throw SRError.bufferFailed }
        try enhance(buffer: buffer, deblur: deblur, darken: darken)

        progress(0.92, "收尾…")
        guard let out = buffer.makeCGImageTakingOwnership() else { throw SRError.bufferFailed }
        return out
    }

    // MARK: - Metal pass

    private func enhance(buffer: RGBABuffer, deblur: Double, darken: Double) throws {
        guard let device, let queue, let pipeline else {
            throw SRError.predictionFailed("Metal 不可用")
        }

        let w = buffer.width
        let h = buffer.height

        let inDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                              width: w, height: h, mipmapped: false)
        inDesc.usage = [.shaderRead]
        inDesc.storageMode = .shared
        guard let inTex = device.makeTexture(descriptor: inDesc) else { throw SRError.bufferFailed }
        inTex.replace(region: MTLRegionMake2D(0, 0, w, h),
                      mipmapLevel: 0,
                      withBytes: buffer.data,
                      bytesPerRow: w * 4)

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                               width: w, height: h, mipmapped: false)
        outDesc.usage = [.shaderWrite]
        outDesc.storageMode = .shared
        guard let outTex = device.makeTexture(descriptor: outDesc) else { throw SRError.bufferFailed }

        guard let cmd = queue.makeCommandBuffer(),
              let encoder = cmd.makeComputeCommandEncoder() else {
            throw SRError.predictionFailed("命令缓冲创建失败")
        }

        var deblurValue = Float(deblur)
        var darkenValue = Float(darken)

        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&deblurValue, length: MemoryLayout<Float>.size, index: 0)
        encoder.setBytes(&darkenValue, length: MemoryLayout<Float>.size, index: 1)

        let tg = MTLSize(width: 16, height: 8, depth: 1)
        encoder.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
                                threadsPerThreadgroup: tg)
        encoder.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()

        if let error = cmd.error {
            throw SRError.predictionFailed(error.localizedDescription)
        }

        outTex.getBytes(buffer.data,
                        bytesPerRow: w * 4,
                        from: MTLRegionMake2D(0, 0, w, h),
                        mipmapLevel: 0)
    }
}
