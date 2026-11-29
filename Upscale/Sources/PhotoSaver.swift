import Photos
import UIKit

enum PhotoSaver {
    /// 写进相册（只请求「添加」权限）
    static func save(_ image: UIImage) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "PhotoSaver", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "没有相册写入权限，去 设置 → 隐私 → 照片 里打开。"])
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAsset(from: image)
        }
    }

    /// 导出成临时 PNG，给分享按钮用
    static func temporaryPNG(_ image: UIImage, name: String) -> URL? {
        guard let data = image.pngData() else { return nil }
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(name.hasSuffix(".png") ? name : name + ".png")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
