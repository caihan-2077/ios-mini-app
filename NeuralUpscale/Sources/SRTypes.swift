import Foundation

/// 内容类型决定走哪个引擎：照片走 ESRGAN，动画/线稿走 Anime4K 金属链。
enum SRContent: String, CaseIterable, Identifiable {
    case photo
    case anime
    case lineart

    var id: String { rawValue }

    var title: String {
        switch self {
        case .photo: return "照片"
        case .anime: return "动画"
        case .lineart: return "线稿"
        }
    }

    var hint: String {
        switch self {
        case .photo: return "ESRGAN · AI"
        case .anime: return "Anime4K · 快"
        case .lineart: return "Anime4K · 锐"
        }
    }

    var engine: SREngine {
        switch self {
        case .photo: return .esrgan
        case .anime, .lineart: return .anime4kMetal
        }
    }
}

enum SREngine {
    case esrgan
    case anime4kMetal
}

enum SRError: LocalizedError {
    case noImage
    case modelMissing(String)
    case bufferFailed
    case predictionFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noImage:
            return "读不到这张图，换一张试试。"
        case .modelMissing(let name):
            return "包里没有模型 \(name)，这次构建没把模型打进去。"
        case .bufferFailed:
            return "像素缓冲申请失败，图太大了。"
        case .predictionFailed(let msg):
            return "推理失败：\(msg)"
        case .cancelled:
            return "已取消。"
        }
    }
}

struct SRRunOptions {
    var content: SRContent = .photo
    var scale: Int = 4
    /// 动画/线稿档的强度：去模糊量
    var deblur: Double = 0.45
    /// 线条加深
    var darken: Double = 0.25

    var engine: SREngine { content.engine }
}

/// 一次放大的完整尺寸计划：先按内存上限决定「真正送进引擎的输入尺寸」，
/// 再由引擎 factor 出图，最后缩/放到用户要的倍率。UI 和引擎用同一个纯函数，不会对不上。
struct SRPlan {
    /// 输出长边硬上限。8192² 的 RGBA8 已经 268 MB，再大 A 系列会被 jetsam 干掉。
    static let maxOutputSide = 8192

    let sourceW: Int
    let sourceH: Int
    /// 实际送进引擎的输入尺寸（可能为省内存而缩小）
    let inputW: Int
    let inputH: Int
    let outputW: Int
    let outputH: Int
    let scale: Int
    /// ESRGAN 用 2 / 4；Metal 引擎直接用 scale
    let factor: Int
    let engine: SREngine

    var capped: Bool { inputW < sourceW || inputH < sourceH }

    /// 相对原图真正放大到的倍数
    var effectiveScale: Double {
        Double(outputW) / Double(max(1, sourceW))
    }

    static func make(sourceW: Int, sourceH: Int, scale: Int, engine: SREngine) -> SRPlan {
        let sw0 = max(1, sourceW)
        let sh0 = max(1, sourceH)
        let targetLong = Double(max(sw0, sh0)) * Double(scale)
        let shrink = targetLong > Double(maxOutputSide) ? Double(maxOutputSide) / targetLong : 1.0
        let sw = max(1, Int((Double(sw0) * shrink).rounded()))
        let sh = max(1, Int((Double(sh0) * shrink).rounded()))

        var factor = scale
        if engine == .esrgan {
            if scale == 2 {
                factor = 2
            } else if scale == 3 {
                // 装得下就用 4× 出图再缩到 3×，装不下退回 2× 再补 1.5×
                factor = Double(max(sw, sh)) * 4.0 <= Double(maxOutputSide) ? 4 : 2
            } else {
                factor = 4
            }
        }

        return SRPlan(sourceW: sw0,
                      sourceH: sh0,
                      inputW: sw,
                      inputH: sh,
                      outputW: max(1, sw * scale),
                      outputH: max(1, sh * scale),
                      scale: scale,
                      factor: factor,
                      engine: engine)
    }
}
