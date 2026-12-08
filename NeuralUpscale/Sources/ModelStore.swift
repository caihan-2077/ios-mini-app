import CoreML
import Foundation

/// 一个已加载的 Core ML 超分模型。
struct SRModel {
    let model: MLModel
    let inputName: String
    let outputName: String
    let side: Int
    let factor: Int
}

/// 模型只加载一次，之后复用；Core ML 首次加载会 JIT 编译，放在后台线程做。
final class ModelStore {
    static let shared = ModelStore()

    private var cache: [String: SRModel] = [:]
    private let lock = NSLock()

    func model(named: String, factor: Int, side: Int) throws -> SRModel {
        lock.lock()
        defer { lock.unlock() }

        if let hit = cache[named] { return hit }

        guard let url = Bundle.main.url(forResource: named, withExtension: "mlmodelc") else {
            throw SRError.modelMissing(named)
        }

        let config = MLModelConfiguration()
        // RRDBNet 的逐通道 concat / 残差在 ANE 上没有收益，官方实现也是全 GPU
        config.computeUnits = .cpuAndGPU

        let model: MLModel
        do {
            model = try MLModel(contentsOf: url, configuration: config)
        } catch {
            throw SRError.predictionFailed("加载模型失败：\(error.localizedDescription)")
        }

        let desc = model.modelDescription
        let inputName = desc.inputDescriptionsByName.keys.first ?? "input"
        let outputName = desc.outputDescriptionsByName.keys.first ?? "var_4053"

        let loaded = SRModel(model: model,
                             inputName: inputName,
                             outputName: outputName,
                             side: Self.inputSide(desc) ?? side,
                             factor: factor)
        cache[named] = loaded
        return loaded
    }

    /// 从模型描述里读输入边长；读不到就用调用方给的默认值。
    private static func inputSide(_ desc: MLModelDescription) -> Int? {
        for (_, d) in desc.inputDescriptionsByName {
            guard let constraint = d.multiArrayConstraint else { continue }
            let shape = constraint.shape.map { $0.intValue }
            if let last = shape.last, last > 0 { return last }
        }
        return nil
    }
}
