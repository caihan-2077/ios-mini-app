import SwiftUI
import UIKit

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

    // 出口
    @State private var mode: FloodEngine.AttackMode = .local
    @State private var proxies: [Socks5.Node] = []
    @State private var splitParams = true

    @State private var snapshot = FloodSnapshot()
    @State private var alertText: String?

    // 必须是 @StateObject：`let` 会在视图每次重建时换一个新引擎，
    // 旧引擎的定时器和在途连接还活着，就成了「上限之外的第二份压力」
    @StateObject private var engine = FloodEngine()
    private let ticker = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    private let storeKey = "flood.proxies.v1"

    var body: some View {
        NavigationStack {
            Form {
                targetSection
                modeSection
                if mode != .local {
                    proxySection
                }
                pressureSection
                controlSection
                if snapshot.started > 0 || snapshot.running || !snapshot.lanes.isEmpty {
                    liveSection
                    laneSection
                }
                if mode != .local, !proxies.isEmpty {
                    testSection
                }
                if !snapshot.nodes.isEmpty {
                    nodeSection
                }
                if !snapshot.log.isEmpty {
                    logSection
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Status 压测")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button {
                        hideKeyboard()
                    } label: {
                        Text("完成").fontWeight(.semibold)
                    }
                }
            }
            .onReceive(ticker) { _ in
                snapshot = engine.snapshot()
            }
            .onAppear {
                if proxies.isEmpty { proxies = loadNodes() }
            }
            .onChange(of: proxies) { _ in
                saveNodes()
            }
            .onChange(of: mode) { value in
                if value != .local, proxies.isEmpty {
                    proxies = [Socks5.Node()]
                }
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
                .submitLabel(.done)
                .onSubmit { hideKeyboard() }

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
            Text("握手里的 Host 始终用这里填的域名；SRV 只决定连到哪个 IP:端口。走代理时把同一个域名交给节点去解析。")
        }
    }

    private var modeSection: some View {
        Section {
            Picker("攻击模式", selection: $mode) {
                ForEach(FloodEngine.AttackMode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("出口")
        } footer: {
            Text(mode.detail)
        }
    }

    private var proxySection: some View {
        Section {
            ForEach($proxies) { $node in
                proxyEditor(node: $node)
            }
            .onDelete { offsets in
                proxies.remove(atOffsets: offsets)
            }

            Button {
                proxies.append(Socks5.Node())
            } label: {
                Label("添加节点", systemImage: "plus.circle")
            }

            Toggle("参数均分到每个通道", isOn: $splitParams)
        } header: {
            Text("SOCKS5 节点（\(proxies.count)）")
        } footer: {
            Text(splitParams
                 ? "主页的 CPS / 并发上限是总目标：\(max(1, activeProxyCount + (mode == .both ? 1 : 0))) 条通道平分。"
                 : "每个通道各用一整套主页参数：总压力 = 参数 × 通道数，注意别把手机或对方打爆。")
        }
    }

    private func proxyEditor(node: Binding<Socks5.Node>) -> some View {
        let test = snapshot.tests[node.wrappedValue.id]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("节点 IP / 域名", text: node.host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.callout)
                Divider().frame(height: 18)
                TextField("端口", text: node.port)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                    .font(.callout)
            }

            HStack(spacing: 8) {
                TextField("用户名（可选）", text: node.user)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.callout)
                Divider().frame(height: 18)
                SecureField("密码（可选）", text: node.pass)
                    .font(.callout)
            }

            HStack(spacing: 10) {
                Button {
                    testConnection(node.wrappedValue)
                } label: {
                    HStack(spacing: 5) {
                        if test?.busy == true {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                        }
                        Text(test?.busy == true ? "测试中" : "测连通")
                            .font(.footnote)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(test?.busy == true || !node.wrappedValue.isValid)

                label(for: node.wrappedValue)

                Spacer()

                if let test, !test.message.isEmpty {
                    Text(test.message)
                        .font(.caption2)
                        .foregroundStyle(testColor(test.state))
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func label(for node: Socks5.Node) -> some View {
        Group {
            if !node.isValid {
                Text("待填").foregroundStyle(.secondary)
            } else if node.needsAuth {
                Text("需认证").foregroundStyle(.blue)
            } else {
                Text("免认证").foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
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
                ForEach(FloodEngine.CloseMode.allCases) { item in
                    Text(item.title).tag(item)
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
            Text("并发上限是「软上限」：并发一打满，发送速率就自动减半（再打满再减半），不会丢任何一条请求；并发退下去之后速率会自己慢慢爬回目标值。\n\niOS 只有前台能跑，锁屏或切后台会被系统挂起。每条在途连接占一个线程：并发 512 约等于 512 个线程，手机发热与卡顿会明显，建议先 32 起步、逐步往上加。")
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
            if !snapshot.mode.isEmpty {
                LabeledContent("出口", value: snapshot.mode)
            }
        }
    }

    private var liveSection: some View {
        Section("实时") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                metric("已发起", "\(snapshot.started)")
                metric("成功", "\(snapshot.ok)")
                metric("超时", "\(snapshot.timeout)")
                metric("重置/拒绝", "\(snapshot.reset)")
                metric("未完成", "\(snapshot.aborted)")
                metric("实际 CPS", String(format: "%.1f", snapshot.cps))
                metric("出向估算", String(format: "%.2f Mbps", snapshot.mbps))
                metric("成功率", String(format: "%.1f%%", snapshot.successRate * 100))
                metric("超时率", String(format: "%.1f%%", snapshot.timeoutRate * 100))
                metric("峰值并发", "\(snapshot.peakAlive)")
                metric("降速倍数", String(format: "×%.2f", snapshot.factor))
                metric("RTT 平均", snapshot.rttAvg > 0 ? String(format: "%.0f ms", snapshot.rttAvg) : "—")
                metric("耗时", String(format: "%.1f s", snapshot.elapsed))
            }
            if snapshot.throttles > 0 {
                Text(snapshot.factor > 1.01
                     ? "并发已满 \(snapshot.throttles) 次，当前按原速率的 1/\(Int(snapshot.factor.rounded())) 发送（不丢请求）"
                     : "并发打满过 \(snapshot.throttles) 次，速率已恢复到目标值")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if snapshot.aborted > 0 {
                Text("已发起 \(snapshot.started) = 成功 \(snapshot.ok) + 超时 \(snapshot.timeout) + 重置 \(snapshot.reset) + 失败 \(snapshot.other) + 未完成 \(snapshot.aborted)")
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

    private var laneSection: some View {
        Section {
            ForEach(snapshot.lanes) { lane in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(lane.name)
                            .font(.footnote.monospaced())
                            .lineLimit(1)
                        Text(lane.kind)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if lane.dead {
                            Text("已停")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                        Spacer()
                        Text(String(format: "%.1f/s", lane.cps))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        counter("发起", "\(lane.started)")
                        counter("成功", "\(lane.ok)", .green)
                        counter("失败", "\(lane.answered - lane.ok)", .red)
                        counter("成功率", String(format: "%.0f%%", lane.successRate * 100))
                        counter("RTT", lane.rttAvg > 0 ? String(format: "%.0fms", lane.rttAvg) : "—")
                    }

                    if let error = lane.lastError {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text(snapshot.running ? "通道（实时）" : "通道（最终结果）")
        } footer: {
            if snapshot.running {
                Text("每条通道各自统计，主页的汇总数就是这些行相加。")
            } else if let finishedAt = snapshot.finishedAt {
                Text("结束于 \(finishedAt.formatted(date: .omitted, time: .standard))")
            }
        }
    }

    private var testSection: some View {
        Section("节点连通性") {
            ForEach(proxies) { node in
                let test = snapshot.tests[node.id]
                let message = (test?.message.isEmpty == false) ? (test?.message ?? "") : "未测试"
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(testColor(test?.state ?? .idle))
                        .frame(width: 8, height: 8)
                        .padding(.top, 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.label)
                            .font(.footnote.monospaced())
                        Text(message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    if let rtt = test?.rtt {
                        Text(String(format: "%.0f ms", rtt))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var nodeSection: some View {
        Section("目标地址") {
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

    // MARK: 小组件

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

    private func counter(_ title: String, _ value: String, _ color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit())
                .foregroundStyle(color)
        }
    }

    private func testColor(_ state: NodeTest.State) -> Color {
        switch state {
        case .idle: return .secondary
        case .running: return .blue
        case .ok: return .green
        case .fail: return .red
        }
    }

    // MARK: 动作

    /// numberPad 没有回车键，必须显式让第一响应者辞职，否则键盘收不起来
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }

    private var activeProxyCount: Int {
        proxies.filter { $0.isValid }.count
    }

    private func startRun() {
        hideKeyboard()
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            alertText = "先填目标域名或 IP。"
            return
        }
        guard let port = UInt16(portText.filter(\.isNumber)), port > 0 else {
            alertText = "端口必须是 1～65535。"
            return
        }

        var validProxies: [Socks5.Node] = []
        if mode != .local {
            validProxies = proxies.filter { $0.isValid }
            guard !validProxies.isEmpty else {
                alertText = "代理模式至少要有一个填好的节点（地址 + 端口）。"
                return
            }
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
        config.mode = mode
        config.proxies = validProxies
        config.splitParams = splitParams

        engine.start(config)
        snapshot = engine.snapshot()
    }

    private func testConnection(_ node: Socks5.Node) {
        hideKeyboard()
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            alertText = "先在「目标」里填域名或 IP，再测节点。"
            return
        }
        guard let port = UInt16(portText.filter(\.isNumber)), port > 0 else {
            alertText = "端口必须是 1～65535。"
            return
        }
        let protocolID = Int32(protocolText.filter(\.isNumber)) ?? 0
        engine.testNode(node, host: trimmed, port: port,
                        protocolID: protocolID, timeout: 10, useSRV: useSRV)
    }

    private func loadNodes() -> [Socks5.Node] {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let list = try? JSONDecoder().decode([Socks5.Node].self, from: data) else {
            return []
        }
        return list
    }

    private func saveNodes() {
        guard let data = try? JSONEncoder().encode(proxies) else { return }
        UserDefaults.standard.set(data, forKey: storeKey)
    }
}

#Preview {
    ContentView()
}
