import SwiftUI

struct ContentView: View {
    @State private var showSplash = true

    // 页面自己的背景色（--bg: #1b0f33），用它填状态栏和底部安全区，避免出现白边
    private let pageBackground = Color(red: 0x1b / 255.0, green: 0x0f / 255.0, blue: 0x33 / 255.0)

    var body: some View {
        ZStack {
            pageBackground.ignoresSafeArea()

            WebScreen()
                .ignoresSafeArea(edges: .bottom)

            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(false)
        .task {
            // 开屏图停留 2 秒；WebView 在这 2 秒里已经把页面加载好了
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation(.easeOut(duration: 0.35)) {
                showSplash = false
            }
        }
    }
}

#Preview {
    ContentView()
}
