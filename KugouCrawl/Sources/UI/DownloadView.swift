import SwiftUI
import UIKit

struct DownloadView: View {
    @EnvironmentObject private var model: AppModel
    @State private var input = ""
    @State private var showLog = false

    private var lines: [String] { KGEngine.parseList(input) }
    private var isBatch: Bool { lines.count > 1 }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.13), .black],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        inputCard
                        optionsCard
                        if isBatch { batchCard }
                        actionRow
                        jobsSection
                        logSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: 输入

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isBatch ? "批量清单（\(lines.count) 条）" : "目标")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    if let s = UIPasteboard.general.string { input = s }
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            ZStack(alignment: .topLeading) {
                if input.isEmpty {
                    Text("关键词 / 32 位 hash / 分享链接\n多行即批量，`#` 开头是注释")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                }
                TextEditor(text: $input)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96, maxHeight: 180)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.06)))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }

    // MARK: 选项

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("音质").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 8) {
                    ForEach(Quality.allCases) { q in
                        GlassPill(title: q.short, subtitle: nil, isOn: model.quality == q) {
                            model.quality = q
                        }
                    }
                }
                Text(qualityHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Toggle(isOn: $model.writeTag) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("写入标签").font(.system(size: 13))
                    Text("标题 / 歌手 / 专辑 / 封面 / 内嵌歌词")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.accentColor)

            if !isBatch {
                HStack {
                    Text("搜索结果取第 N 条").font(.system(size: 13))
                    Spacer()
                    Stepper("\(model.pick)", value: $model.pick, in: 1...20)
                        .labelsHidden()
                    Text("\(model.pick)").font(.system(size: 13, design: .monospaced))
                        .frame(width: 22)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }

    private var qualityHint: String {
        switch model.quality {
        case .standard: return "128k mp3，免登录也能拿免费曲"
        case .high: return "320k mp3；被 status=2 拒时自动降到 128k"
        case .lossless: return "无损 FLAC；逐级降 320 / 128"
        case .hires: return "先试 HiRes hash，再退 FLAC / 320 / 128"
        }
    }

    private var batchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("并发线程").font(.system(size: 13))
                Spacer()
                Stepper("\(model.workers)", value: $model.workers, in: 1...8)
                    .labelsHidden()
                Text("\(model.workers)").font(.system(size: 13, design: .monospaced))
                    .frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("提交间隔").font(.system(size: 13))
                    Spacer()
                    Text(String(format: "%.1fs", model.rate))
                        .font(.system(size: 13, design: .monospaced))
                }
                Slider(value: $model.rate, in: 0...3, step: 0.1)
                    .tint(.accentColor)
                Text("0 容易触发风控，建议 1.0 ~ 2.0")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                if isBatch {
                    model.runBatch(lines)
                } else if let first = lines.first {
                    model.grabSingle(first)
                }
            } label: {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .opacity(model.running ? 1 : 0)
                        .frame(width: model.running ? nil : 0)
                    Text(model.running ? "运行中" : (isBatch ? "开始批量" : "开始下载"))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
            }
            .buttonStyle(.plain)
            .disabled(model.running || lines.isEmpty)
            .glassSurface(corner: 18, tint: Color.accentColor.opacity(0.4), interactive: true)

            Button {
                input = ""
                model.jobs = []
                model.logLines = []
            } label: {
                Text("清空")
                    .frame(width: 70)
                    .padding(.vertical, 13)
            }
            .buttonStyle(.plain)
            .glassSurface(corner: 18, interactive: true)
        }
    }

    // MARK: 任务列表

    @ViewBuilder
    private var jobsSection: some View {
        if !model.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("任务").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(model.jobs.filter { $0.state == .done || $0.state == .skipped }.count)/\(model.jobs.count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ForEach(model.jobs) { job in
                    jobRow(job)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(corner: 22)
        }
    }

    private func jobRow(_ job: Job) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: job.state.symbol)
                .font(.system(size: 14))
                .foregroundStyle(job.state.color)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.title.isEmpty ? job.target : job.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !job.qualityText.isEmpty {
                        Text(job.qualityText)
                            .font(.system(size: 10))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                    }
                    Text(job.message)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if job.state == .running && job.progress > 0 {
                    ProgressView(value: job.progress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                        .frame(height: 3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    // MARK: 日志

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showLog.toggle() }
            } label: {
                HStack {
                    Text("日志").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(model.logLines.count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Image(systemName: showLog ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if showLog {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(model.logLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                }
                .frame(height: 190)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.35)))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }
}
