import PhotosUI
import SwiftUI

struct ContentView: View {
    @StateObject private var job = SRJob()

    @State private var pickerItem: PhotosPickerItem?
    @State private var showPicker = false
    @State private var source: UIImage?
    @State private var result: UIImage?
    @State private var content: SRContent = .photo
    @State private var scale: Int = 4
    @State private var errorText: String?
    @State private var showOriginal = false
    @State private var savedTick = 0

    var body: some View {
        ZStack {
            background.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 14) {
                    header
                    imageCard
                    if let source { sizeLine(source) }
                    contentRow
                    scaleRow
                    runSection
                    if let result { resultCard(result) }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 48)
            }
        }
        .preferredColorScheme(.dark)
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .images)
        .onChange(of: pickerItem) { _, newItem in
            load(newItem)
        }
        .alert("出错了", isPresented: Binding(get: { errorText != nil },
                                             set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }

    // MARK: - 组件

    private var background: some View {
        LinearGradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.11),
                                Color(red: 0.10, green: 0.07, blue: 0.18),
                                Color(red: 0.04, green: 0.05, blue: 0.09)],
                       startPoint: .topLeading,
                       endPoint: .bottomTrailing)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AI 超分")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white)
            Text("本地推理 · 照片走 ESRGAN，动画/线稿走 Anime4K Metal")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private var preview: UIImage? {
        if result != nil && !showOriginal { return result }
        return source
    }

    private var imageCard: some View {
        VStack(spacing: 12) {
            ZStack {
                if let shown = preview {
                    Image(uiImage: shown)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            if result != nil {
                                Text(showOriginal ? "原图" : "结果")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .glassSurface(corner: 999)
                                    .padding(8)
                            }
                        }
                        .onTapGesture {
                            if result != nil { showOriginal.toggle() }
                        }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 32, weight: .light))
                        Text("还没有选图")
                            .font(.callout)
                    }
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, minHeight: 190)
                }
            }

            Button {
                showPicker = true
            } label: {
                Label(source == nil ? "从相册选图" : "换一张",
                      systemImage: "photo.on.rectangle")
                    .font(.system(size: 15, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .glassSurface(corner: 999, interactive: true)
        }
        .padding(14)
        .glassSurface()
    }

    private func sizeLine(_ image: UIImage) -> some View {
        let pw = Int((image.size.width * image.scale).rounded())
        let ph = Int((image.size.height * image.scale).rounded())
        let plan = SRPlan.make(sourceW: pw, sourceH: ph, scale: scale, engine: content.engine)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("\(pw)×\(ph)")
                Text("→")
                Text("\(plan.outputW)×\(plan.outputH)")
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
            }
            if plan.capped {
                Text(String(format: "受内存上限（长边 %d）限制：实际 %.2f×，原图先缩到 %d×%d",
                            SRPlan.maxOutputSide, plan.effectiveScale, plan.inputW, plan.inputH))
            }
        }
        .font(.caption)
        .foregroundStyle(.white.opacity(0.55))
        .padding(.horizontal, 4)
    }

    private var contentRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("内容类型")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.5))
            HStack(spacing: 8) {
                ForEach(SRContent.allCases) { item in
                    GlassPill(title: item.title,
                              subtitle: item.hint,
                              isOn: content == item) {
                        content = item
                    }
                }
                Spacer()
            }
        }
        .padding(.horizontal, 2)
    }

    private var scaleRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("放大倍率")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.5))
            HStack(spacing: 8) {
                ForEach([2, 3, 4], id: \.self) { value in
                    GlassPill(title: "\(value)×",
                              subtitle: value == 3 ? "4×再缩" : nil,
                              isOn: scale == value) {
                        scale = value
                    }
                }
                Spacer()
            }
        }
        .padding(.horizontal, 2)
    }

    private var runSection: some View {
        VStack(spacing: 10) {
            if job.running {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: job.progress)
                        .tint(.white)
                    HStack {
                        Text(job.status)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                        Spacer()
                        Text("\(Int(job.progress * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    Button("取消") { job.cancel() }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .buttonStyle(.plain)
                }
                .padding(14)
                .glassSurface()
            } else {
                Button {
                    start()
                } label: {
                    HStack {
                        Image(systemName: "wand.and.stars")
                        Text(source == nil ? "先选一张图" : "开始放大")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .glassSurface(corner: 999, tint: Color.accentColor.opacity(source == nil ? 0 : 0.45), interactive: source != nil)
                .disabled(source == nil)
                .opacity(source == nil ? 0.5 : 1)
            }
        }
    }

    private func resultCard(_ image: UIImage) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("结果 \(Int((image.size.width * image.scale).rounded()))×\(Int((image.size.height * image.scale).rounded()))")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.8))
                Spacer()
                Text("点图切换 · 屏幕上等比缩放")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }

            HStack(spacing: 8) {
                Button {
                    PhotoSaver.save(image)
                    savedTick += 1
                } label: {
                    Label(savedTick > 0 ? "已存入相册" : "保存到相册",
                          systemImage: "square.and.arrow.down")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .glassSurface(corner: 999, interactive: true)

                Button {
                    showPicker = true
                } label: {
                    Label("换图", systemImage: "photo")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .glassSurface(corner: 999, interactive: true)
            }
        }
        .padding(14)
        .glassSurface()
    }

    // MARK: - 动作

    private func load(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                await MainActor.run { errorText = SRError.noImage.localizedDescription }
                return
            }
            await MainActor.run {
                source = image
                result = nil
                showOriginal = false
                savedTick = 0
            }
        }
    }

    private func start() {
        guard let image = source else { return }
        var options = SRRunOptions()
        options.content = content
        options.scale = scale
        options.deblur = content == .lineart ? 0.6 : 0.45
        options.darken = content == .lineart ? 0.4 : 0.25

        result = nil
        showOriginal = false
        savedTick = 0

        job.start(image: image, options: options) { outcome in
            switch outcome {
            case .success(let output):
                result = output
            case .failure(let error):
                if case SRError.cancelled = error { return }
                errorText = error.localizedDescription
            }
        }
    }
}

#Preview {
    ContentView()
}
