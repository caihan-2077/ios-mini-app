import SwiftUI

@main
struct KugouCrawlApp: App {
    @StateObject private var model = AppModel()

    init() {
        // 先装好崩溃钩子和阶段日志，启动后续所有阶段都有痕迹
        KGLog.shared.stage("App 启动")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }
}
