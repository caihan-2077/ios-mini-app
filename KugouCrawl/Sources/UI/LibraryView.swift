import SwiftUI
import AVFoundation

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var playing: LibItem?

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.13), .black],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 12) {
                        summary

                        if model.library.isEmpty {
                            Text("还没有下载的曲目\n去「下载」或「搜索」页抓一首")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 30)
                        }

                        ForEach(model.library) { item in
                            row(item)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .refreshable { model.refreshLibrary() }
            }
            .navigationTitle("曲库")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.refreshLibrary()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .sheet(item: $playing) { item in
            PlayerView(item: item, lyric: model.lyric(for: item))
        }
    }

    private var summary: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(model.library.count) 首")
                    .font(.system(size: 17, weight: .semibold))
                Text(totalSize)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.refreshLibrary()
            } label: {
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 16))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .glassSurface(corner: 20)
    }

    private var totalSize: String {
        let total = model.library.reduce(0) { $0 + $1.size }
        return String(format: "共 %.1f MB · 可在「文件」App 里取走", Double(total) / 1048576)
    }

    private func row(_ item: LibItem) -> some View {
        Button {
            playing = item
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                    Image(systemName: "music.note")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(item.artist).lineLimit(1)
                        Text("·")
                        Text(item.ext.uppercased())
                        Text("·")
                        Text(item.sizeText)
                        if item.isPreview {
                            Text("试听")
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.3)))
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(corner: 18, interactive: true)
        }
        .buttonStyle(.plain)
        .contextMenu {
            ShareLink(item: URL(fileURLWithPath: item.path)) {
                Label("分享 / 存到文件", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                model.delete(item)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
}

// MARK: - 播放器

struct PlayerView: View {
    let item: LibItem
    let lyric: String?

    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var playing = false
    @State private var position: Double = 0
    @State private var duration: Double = 0
    @State private var observer: Any?
    @State private var showLyric = false

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(red: 0.12, green: 0.1, blue: 0.2), .black],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                VStack(spacing: 22) {
                    Spacer(minLength: 10)

                    ZStack {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(Color.accentColor.opacity(0.2))
                        Image(systemName: "waveform")
                            .font(.system(size: 54, weight: .thin))
                            .foregroundStyle(Color.accentColor)
                    }
                    .frame(width: 200, height: 200)

                    VStack(spacing: 5) {
                        Text(item.title)
                            .font(.system(size: 18, weight: .semibold))
                            .multilineTextAlignment(.center)
                        Text(item.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 24)

                    VStack(spacing: 6) {
                        Slider(value: Binding(get: { position },
                                              set: { newValue in
                            position = newValue
                            player?.seek(to: CMTime(seconds: newValue, preferredTimescale: 600))
                        }), in: 0...max(duration, 1))
                        .tint(.accentColor)
                        HStack {
                            Text(timeText(position))
                            Spacer()
                            Text(timeText(duration))
                        }
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 26)

                    HStack(spacing: 34) {
                        Button { seek(-15) } label: {
                            Image(systemName: "gobackward.15").font(.system(size: 24))
                        }
                        Button { toggle() } label: {
                            Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 58))
                        }
                        Button { seek(30) } label: {
                            Image(systemName: "goforward.30").font(.system(size: 24))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)

                    if let lyric {
                        Button {
                            showLyric = true
                        } label: {
                            Label("看歌词（\(lyric.split(separator: "\n").count) 行）",
                                  systemImage: "text.alignleft")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .glassSurface(corner: 999, interactive: true)
                    }

                    Spacer(minLength: 10)
                }
            }
            .navigationTitle(item.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showLyric) {
                LyricView(text: lyric ?? "", position: position)
            }
        }
        .onAppear { prepare() }
        .onDisappear { teardown() }
    }

    private func prepare() {
        let p = AVPlayer(url: URL(fileURLWithPath: item.path))
        player = p
        duration = max(Double(CMTimeGetSeconds(AVURLAsset(url: URL(fileURLWithPath: item.path)).duration)), 0)
        if !duration.isFinite { duration = 0 }
        observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.4, preferredTimescale: 600),
                                             queue: .main) { time in
            let s = CMTimeGetSeconds(time)
            if s.isFinite { position = s }
        }
        p.play()
        playing = true
    }

    private func teardown() {
        if let observer { player?.removeTimeObserver(observer) }
        player?.pause()
        player = nil
    }

    private func toggle() {
        guard let player else { return }
        if playing {
            player.pause()
        } else {
            player.play()
        }
        playing.toggle()
    }

    private func seek(_ delta: Double) {
        let target = min(max(position + delta, 0), max(duration, 0))
        position = target
        player?.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    private func timeText(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
}

struct LyricView: View {
    let text: String
    let position: Double
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "没有歌词" : text)
                    .font(.system(size: 14))
                    .lineSpacing(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .textSelection(.enabled)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("歌词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
