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
