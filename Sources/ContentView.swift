import SwiftUI

struct ContentView: View {
    @State private var tapCount = 0
    @State private var showSplash = true

    var body: some View {
        ZStack {
            MainScreen(tapCount: $tapCount)

            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .task {
            // 开屏图停留 2 秒，然后淡出
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation(.easeOut(duration: 0.35)) {
                showSplash = false
            }
        }
    }
}

private struct MainScreen: View {
    @Binding var tapCount: Int

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)

            Text("流水线已打通")
                .font(.largeTitle.bold())

            Text("这是空壳版本，用来验证 GitHub Actions 能产出可重签的 ipa。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                tapCount += 1
            } label: {
                Label("点我 \(tapCount)", systemImage: "hand.tap")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .clipShape(Capsule())

            Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                .font(.footnote.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding()
    }
}

#Preview {
    ContentView()
}
