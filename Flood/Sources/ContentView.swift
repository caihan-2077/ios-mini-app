import SwiftUI

struct ContentView: View {
    @State private var host = ""
    @State private var portText = "25565"
    @State private var protocolText = "0"
    @State private var cps: Double = 20
    @State private var duration: Double = 10
    @State private var unlimited = false
    @State private var maxAlive: Double = 32
    @State private var closeMode: FloodEngine.CloseMode = .graceful
    @State private var partialText = "512"
    @State private var useSRV = true

    @State private var snapshot = FloodSnapshot()
    @State private var alertText: String?

    // 必须是 @StateObject：`let` 会在视图每次重建时换一个新引擎，
    // 旧引擎的定时器和在途连接还活着，就成了「上限之外的第二份压力」
    @StateObject private var engine = FloodEngine()
    private let ticker = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            Form {
                targetSection
                pressureSection
                controlSection
                if snapshot.started > 0 || snapshot.running {
                    liveSection
                }
                if !snapshot.nodes.isEmpty {
                    nodeSection
                }
                if !snapshot.log.isEmpty {
                    logSection
                }
            }
            .navigationTitle("Status 压测")
            .onReceive(ticker) { _ in
                snapshot = engine.snapshot()
            }
            .alert("无法开始", isPresented: Binding(
                get: { alertText != nil },
                set: { if !$0 { alertText = nil } }
            )) {
                Button("知道了", role: .cancel) { alertText = nil }
            } message: {
                Text(alertText ?? "")
            }
        }
    }

    // MARK: 分区

    private var targetSection: some View {
        Section {
            TextField("域名或 IP，如 mc.example.com", text: $host)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)

            HStack {
                Text("端口")
                Spacer()
                TextField("25565", text: $portText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 88)
            }

            Toggle("解析 SRV 记录（端口 25565 时）", isOn: $useSRV)

            HStack {
                Text("协议号")
                Spacer()
                TextField("0 = 自动", text: $protocolText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 88)
            }
        } header: {
            Text("目标")
        } footer: {
            Text("握手里的 Host 始终用这里填的域名；SRV 只决定连到哪个 IP:端口。")
        }
    }

    private var pressureSection: some View {
        Section {
            Stepper(value: $cps, in: 1...500, step: 5) {
                LabeledContent("每秒请求", value: "\(Int(cps))")
            }

            Toggle("不限时长（手动停）", isOn: $unlimited)
            if !unlimited {
                Stepper(value: $duration, in: 5...600, step: 5) {
                    LabeledContent("时长", value: "\(Int(duration)) 秒")
                }
            }

            Stepper(value: $maxAlive, in: 1...512, step: 8) {
                LabeledContent("并发上限", value: "\(Int(maxAlive))")
            }

            Picker("关闭方式", selection: $closeMode) {
                ForEach(FloodEngine.CloseMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }

            if closeMode == .rst {
                HStack {
                    Text("只读前 N 字节")
                    Spacer()
                    TextField("512", text: $partialText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 88)
                }
            }
        } header: {
            Text("压力")
        } footer: {
            Text("iOS 只有前台能跑，锁屏或切后台会被系统挂起。每条在途连接占一个线程：并发 512 约等于 512 个线程，手机发热与卡顿会明显，建议先 32 起步、逐步往上加。")
        }
    }

    private var controlSection: some View {
        Section {
            Button {
                if snapshot.running {
                    engine.stop()
                } else {
                    startRun()
                }
            } label: {
                HStack {
                    Spacer()
                    Label(snapshot.running ? "停止" : "开始",
                          systemImage: snapshot.running ? "stop.fill" : "bolt.fill")
                        .font(.headline)
                    Spacer()
                }
            }
            .tint(snapshot.running ? .red : .accentColor)

            LabeledContent("状态", value: snapshot.phase)
        }
    }

    private var liveSection: some View {
        Section("实时") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                metric("已发起", "\(snapshot.started)")
                metric("成功", "\(snapshot.ok)")
                metric("超时", "\(snapshot.timeout)")
                metric("重置/拒绝", "\(snapshot.reset)")
                metric("实际 CPS", String(format: "%.1f", snapshot.cps))
                metric("出向估算", String(format: "%.2f Mbps", snapshot.mbps))
                metric("成功率", String(format: "%.1f%%", snapshot.successRate * 100))
                metric("超时率", String(format: "%.1f%%", snapshot.timeoutRate * 100))
                metric("峰值并发", "\(snapshot.peakAlive)")
                metric("降速倍数", String(format: "%.2f", snapshot.factor))
                metric("RTT 平均", snapshot.rttAvg > 0 ? String(format: "%.0f ms", snapshot.rttAvg) : "—")
                metric("耗时", String(format: "%.1f s", snapshot.elapsed))
            }
            if snapshot.skipped > 0 {
                Text("因并发满跳过 \(snapshot.skipped) 条")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !snapshot.srvLines.isEmpty {
                ForEach(snapshot.srvLines, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var nodeSection: some View {
        Section("节点") {
            ForEach(snapshot.nodes) { node in
                HStack {
                    Text(node.ip).font(.footnote.monospaced())
                    Spacer()
                    Text("\(node.ok)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.green)
                    Text("/ \(node.fail)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var logSection: some View {
        Section("日志") {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(snapshot.log.suffix(12).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: 动作

    private func startRun() {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            alertText = "先填目标域名或 IP。"
            return
        }
        guard let port = UInt16(portText.filter(\.isNumber)), port > 0 else {
            alertText = "端口必须是 1～65535。"
            return
        }
        let protocolID = Int32(protocolText.filter(\.isNumber)) ?? 0
        let partial = Int(partialText.filter(\.isNumber)) ?? 512

        var config = FloodEngine.Config()
        config.host = trimmed
        config.port = port
        config.cps = cps
        config.duration = unlimited ? 0 : duration
        config.maxAlive = Int(maxAlive)
        config.closeMode = closeMode
        config.partialBytes = closeMode == .rst ? partial : 0
        config.useSRV = useSRV
        config.protocolID = protocolID

        engine.start(config)
        snapshot = engine.snapshot()
    }
}

#Preview {
    ContentView()
}
