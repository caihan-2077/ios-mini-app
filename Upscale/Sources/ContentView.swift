import PhotosUI
import SwiftUI
import UIKit

struct Output: Identifiable {
    let id = UUID()
    let image: UIImage
    let name: String
    var pixelText: String {
        let w = Int(image.size.width * image.scale)
        let h = Int(image.size.height * image.scale)
        return "\(w) × \(h)"
    }
}

struct ContentView: View {
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var results: [Output] = []

    @State private var mode: UpscaleMode = .photo
    @State private var scale: Double = 2
    @State private var extraSharpen: Double = 0
    @State private var extraClarity: Double = 0
    @State private var denoise: Double = 0

    @State private var busy = false
    @State private var progress: Double = 0
    @State private var alert: String?
    @State private var toast: String?

    private var settings: UpscaleSettings {
        .make(mode: mode, scale: scale, extraSharpen: extraSharpen, extraClarity: extraClarity, denoise: denoise)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("模式", selection: $mode) {
                        ForEach(UpscaleMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(mode.hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("处理方式")
                }

                Section {
                    Picker("倍率", selection: $scale) {
                        Text("1.5×").tag(1.5)
                        Text("2×").tag(2.0)
                        Text("3×").tag(3.0)
                        Text("4×").tag(4.0)
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("锐化微调")
                            Spacer()
                            Text(String(format: "%+.2f", extraSharpen))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $extraSharpen, in: -0.4...0.8, step: 0.05)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("对比微调")
                            Spacer()
                            Text(String(format: "%+.2f", extraClarity))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $extraClarity, in: -0.2...0.6, step: 0.05)
                    }

                    Toggle("先降噪（噪点多的照片）", isOn: Binding(
                        get: { denoise > 0 },
                        set: { denoise = $0 ? 0.5 : 0 }
                    ))
                } header: {
                    Text("参数")
                }

                Section {
                    PhotosPicker(selection: $pickerItems,
                                 maxSelectionCount: 8,
                                 matching: .images,
                                 photoLibrary: .shared()) {
                        Label(images.isEmpty ? "选择图片" : "重新选择（已选 \(images.count) 张）",
                              systemImage: "photo.badge.plus")
                    }

                    if !images.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 64, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    Button {
                        start()
                    } label: {
                        HStack {
                            Spacer()
                            if busy {
                                ProgressView().padding(.trailing, 6)
                                Text("处理中 \(Int(progress * 100))%")
                            } else {
                                Label("开始处理", systemImage: "wand.and.stars")
                            }
                            Spacer()
                        }
                    }
                    .disabled(images.isEmpty || busy)
                } header: {
                    Text("图片")
                } footer: {
                    Text("单张输出上限约 3000 万像素（约 120 MB）；超了会提示你把倍率调小。")
                }

                if !results.isEmpty {
                    Section("结果") {
                        ForEach(results) { out in
                            ResultRow(output: out, toast: $toast)
                        }
                    }
                }
            }
            .navigationTitle("画质放大")
            .onChange(of: pickerItems) { _, newValue in
                loadPicked(newValue)
            }
            .alert("出错了", isPresented: Binding(
                get: { alert != nil },
                set: { if !$0 { alert = nil } }
            )) {
                Button("知道了", role: .cancel) { alert = nil }
            } message: {
                Text(alert ?? "")
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 24)
                        .transition(.opacity)
                        .task(id: toast) {
                            try? await Task.sleep(nanoseconds: 1_600_000_000)
                            withAnimation { self.toast = nil }
                        }
                }
            }
        }
    }

    // MARK: 动作

    private func loadPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var loaded: [UIImage] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    loaded.append(img)
                }
            }
            await MainActor.run {
                images = loaded
                results = []
            }
        }
    }

    private func start() {
        guard !images.isEmpty, !busy else { return }
        let cfg = settings
        let sources = images
        busy = true
        progress = 0
        results = []

        DispatchQueue.global(qos: .userInitiated).async {
            let upscaler = Upscaler()
            var outs: [Output] = []
            var firstError: String?

            for (index, image) in sources.enumerated() {
                do {
                    let out = try upscaler.upscale(image, settings: cfg) { part in
                        let overall = (Double(index) + part) / Double(sources.count)
                        DispatchQueue.main.async { self.progress = overall }
                    }
                    outs.append(Output(image: out,
                                       name: "upscaled-\(index + 1)-\(Int(cfg.scale * 100))"))
                } catch {
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }

            DispatchQueue.main.async {
                self.results = outs
                self.busy = false
                self.progress = 1
                if let firstError { self.alert = firstError }
            }
        }
    }
}

private struct ResultRow: View {
    let output: Output
    @Binding var toast: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(uiImage: output.image)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text("已完成").font(.subheadline.weight(.medium))
                Text(output.pixelText)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task {
                    do {
                        try await PhotoSaver.save(output.image)
                        toast = "已保存到相册"
                    } catch {
                        toast = error.localizedDescription
                    }
                }
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .buttonStyle(.borderless)

            if let url = PhotoSaver.temporaryPNG(output.image, name: output.name) {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 2)
    }
}

#Preview {
    ContentView()
}
