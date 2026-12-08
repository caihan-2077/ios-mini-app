import Combine
import Foundation
import UIKit

/// 把一次放大任务丢到后台队列，进度回主线程；支持中途取消。
final class SRJob: ObservableObject {
    @Published var progress: Double = 0
    @Published var status: String = ""
    @Published var running: Bool = false

    private let lock = NSLock()
    private var cancelFlag = false
    private let esrgan = ESRGANRunner()
    private let metal = MetalLineEngine.shared

    func cancel() {
        lock.lock()
        cancelFlag = true
        lock.unlock()
    }

    private func isCancelled() -> Bool {
        lock.lock()
        let value = cancelFlag
        lock.unlock()
        return value
    }

    func start(image: UIImage,
               options: SRRunOptions,
               completion: @escaping (Result<UIImage, Error>) -> Void) {
        lock.lock()
        cancelFlag = false
        lock.unlock()

        running = true
        progress = 0
        status = "准备…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome: Result<UIImage, Error>
            do {
                guard let cg = ImageBridge.upright(image) else { throw SRError.noImage }
                let plan = SRPlan.make(sourceW: cg.width,
                                       sourceH: cg.height,
                                       scale: options.scale,
                                       engine: options.engine)
                let rendered: CGImage
                switch options.engine {
                case .esrgan:
                    rendered = try self.esrgan.run(cg: cg,
                                                   plan: plan,
                                                   progress: { fraction, text in
                                                       self.publish(fraction, text)
                                                   },
                                                   isCancelled: { self.isCancelled() })
                case .anime4kMetal:
                    rendered = try self.metal.run(cg: cg,
                                                  plan: plan,
                                                  deblur: options.deblur,
                                                  darken: options.darken,
                                                  progress: { fraction, text in
                                                      self.publish(fraction, text)
                                                  },
                                                  isCancelled: { self.isCancelled() })
                }
                outcome = .success(UIImage(cgImage: rendered))
            } catch {
                outcome = .failure(error)
            }

            DispatchQueue.main.async {
                self.running = false
                self.progress = 1
                completion(outcome)
            }
        }
    }

    private func publish(_ fraction: Double, _ text: String) {
        DispatchQueue.main.async {
            self.progress = fraction
            self.status = text
        }
    }
}
