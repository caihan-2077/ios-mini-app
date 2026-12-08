import SwiftUI
import UIKit

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @State private var keyword = ""
    @State private var results: [KGTrack] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var detail: KGTrack?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                background

                ScrollView {
                    VStack(spacing: 14) {
                        searchBar

                        if let errorText {
                            Text(errorText)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                        }

                        if results.isEmpty && !loading {
                            emptyHint
                        }

                        ForEach(results) { track in
                            row(track)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.large)
        }
        .sheet(item: $detail) { track in
            TrackDetailView(track: track)
                .environmentObject(model)
        }
    }

    private var background: some View {
        LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.13),
                                Color(red: 0.03, green: 0.03, blue: 0.06)],
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }

    private var searchBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("歌名 / 歌手 / hash / 分享链接", text: $keyword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.search)
                    .onSubmit { runSearch() }
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                        results = []
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            HStack(spacing: 10) {
                Button {
                    runSearch()
                } label: {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .opacity(loading ? 1 : 0)
                            .frame(width: loading ? nil : 0)
                        Text(loading ? "搜索中" : "搜索")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                }
                .disabled(loading || keyword.trimmingCharacters(in: .whitespaces).isEmpty)
                .buttonStyle(.plain)
                .glassSurface(corner: 16, tint: Color.accentColor.opacity(0.35), interactive: true)

                Button {
                    UIPasteboard.general.string.map { keyword = $0; runSearch() }
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .frame(width: 46, height: 42)
                }
                .buttonStyle(.plain)
                .glassSurface(corner: 16, interactive: true)
            }
        }
        .padding(12)
        .glassSurface(corner: 22)
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("搜什么都能贴")
                .font(.system(size: 15, weight: .semibold))
            Text("关键词「晴天 周杰伦」\n32 位 hash\nhttps://t1.kugou.com/xxxx 短链\nAPP 里「分享 → 复制链接」整段")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassSurface(corner: 22)
    }

    private func row(_ track: KGTrack) -> some View {
        Button {
            detail = track
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(track.name.isEmpty ? "(无标题)" : track.name)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(track.artist.isEmpty ? "未知" : track.artist)
                            .lineLimit(1)
                        Text("·")
                        Text(track.durationText)
                        Text("·")
                        Text("\(track.hash.prefix(8))")
                            .monospaced()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                    if !track.qualityTags.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(track.qualityTags, id: \.self) { tag in
                                Text(tag)
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.22)))
                            }
                        }
                    }
                }
                Spacer(minLength: 6)
                Button {
                    model.grabSingle(track.hash)
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(corner: 20, interactive: true)
        }
        .buttonStyle(.plain)
    }

    private func runSearch() {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return }
        focused = false
        loading = true
        errorText = nil
        Task {
            let hits = await KGAPI.search(q, limit: 20)
            await MainActor.run {
                results = hits
                loading = false
                if hits.isEmpty { errorText = "没有结果，换个写法试试" }
            }
        }
    }
}

// MARK: - 详情

struct TrackDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let track: KGTrack

    @State private var quality: Quality = .high
    @State private var busy = false
    @State private var resultLine: String?
    @State private var directURL: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header

                    VStack(alignment: .leading, spacing: 8) {
                        Text("音质").font(.system(size: 13, weight: .semibold))
                        HStack(spacing: 8) {
                            ForEach(Quality.allCases) { q in
                                GlassPill(title: q.short, subtitle: nil, isOn: quality == q) {
                                    quality = q
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface(corner: 20)

                    VStack(alignment: .leading, spacing: 10) {
                        infoRow("hash", track.hash)
                        if let v = track.hqHash { infoRow("hq_hash", v) }
                        if let v = track.sqHash { infoRow("sq_hash", v) }
                        if let v = track.resHash { infoRow("res_hash", v) }
                        infoRow("album_id", track.albumID)
                        infoRow("audio_id", track.audioID)
                        infoRow("时长", track.durationText)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassSurface(corner: 20)

                    if let resultLine {
                        Text(resultLine)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }

                    if let directURL {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("直链").font(.system(size: 12, weight: .semibold))
                            Text(directURL)
                                .font(.system(size: 11, design: .monospaced))
                                .lineLimit(4)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = directURL
                            } label: {
                                Label("复制直链", systemImage: "doc.on.doc")
                                    .font(.system(size: 13))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassSurface(corner: 20)
                    }

                    HStack(spacing: 10) {
                        Button {
                            download()
                        } label: {
                            HStack(spacing: 6) {
                                if busy { ProgressView().controlSize(.small) }
                                Text(busy ? "处理中" : "下载到曲库")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .glassSurface(corner: 18, tint: Color.accentColor.opacity(0.4), interactive: true)

                        Button {
                            probeURL()
                        } label: {
                            Text("只取直链")
                                .frame(width: 96)
                                .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .glassSurface(corner: 18, interactive: true)
                    }
                }
                .padding(16)
            }
            .background(LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.13), .black],
                                       startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle("曲目详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onAppear { quality = model.quality }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(track.name.isEmpty ? "(无标题)" : track.name)
                .font(.system(size: 20, weight: .bold))
            Text(track.artist.isEmpty ? "未知" : track.artist)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            HStack(spacing: 5) {
                ForEach(track.qualityTags, id: \.self) { tag in
                    Text(tag)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.22)))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(key)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value.isEmpty ? "-" : value)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func download() {
        busy = true
        resultLine = "已加入下载队列"
        model.quality = quality
        model.grabSingle(track.hash)
        busy = false
    }

    private func probeURL() {
        busy = true
        resultLine = nil
        directURL = nil
        Task {
            let outcome = await KGEngine.grabOne(target: track.hash, quality: quality, pick: 1, dry: true)
            await MainActor.run {
                busy = false
                if let stream = outcome.stream {
                    directURL = stream.url
                    resultLine = "音质 \(stream.quality) | \(stream.via) | \(stream.sizeText) | .\(stream.ext)"
                } else {
                    resultLine = outcome.err ?? "取不到直链"
                }
            }
        }
    }
}
