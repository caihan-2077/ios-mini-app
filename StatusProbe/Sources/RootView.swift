import SwiftUI

/// 开屏：先铺满一张图，1.5 秒后 0.35 秒淡出，露出主界面。
/// 原生启动屏（Info.plist 的 UILaunchScreen.UIImageName）也用同一张图，
/// 所以 App 启动瞬间不会先闪一下白屏。
struct RootView: View {
    @State private var showSplash = true

    var body: some View {
        ZStack {
            ServerStatusView()

            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(.easeOut(duration: 0.35)) {
                showSplash = false
            }
        }
    }
}

struct SplashView: View {
    var body: some View {
        GeometryReader { geo in
            Image("Splash")
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .background(Color.black)
        }
        .ignoresSafeArea()
        .background(Color.black)
    }
}

#Preview {
    RootView()
}
