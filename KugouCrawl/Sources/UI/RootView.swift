import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var splashVisible = true
    @State private var splashOpacity: Double = 1

    var body: some View {
        ZStack {
            TabView {
                SearchView()
                    .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                DownloadView()
                    .tabItem { Label("下载", systemImage: "arrow.down.circle") }
                LibraryView()
                    .tabItem { Label("曲库", systemImage: "music.note.list") }
                AccountView()
                    .tabItem { Label("我的", systemImage: "person.crop.circle") }
            }
            .tint(.accentColor)

            if splashVisible {
                SplashView()
                    .opacity(splashOpacity)
                    .transition(.opacity)
                    .zIndex(9)
            }
        }
        .task { await runSplash() }
    }

    /// 开屏 1.5s，随后 0.3s 淡出
    private func runSplash() async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        withAnimation(.easeOut(duration: 0.3)) {
            splashOpacity = 0
        }
        try? await Task.sleep(nanoseconds: 320_000_000)
        splashVisible = false
    }
}

struct SplashView: View {
    var body: some View {
        ZStack {
            Color.black
            GeometryReader { geo in
                Image("Splash")
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
            .ignoresSafeArea()

            VStack {
                Spacer()
                VStack(spacing: 6) {
                    Text("kugou抓取器")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                    Text("酷狗 / 概念版 · 搜索 下载 歌词 标签")
                        .font(.system(size: 11))
                        .opacity(0.7)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .glassSurface(corner: 18, tint: Color.black.opacity(0.25))
                .padding(.bottom, 54)
            }
        }
        .ignoresSafeArea()
    }
}
