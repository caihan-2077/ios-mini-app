import SwiftUI

/// 极简界面：输入地址，点查询，看结果。没有并发量、速率、持续时间这些参数——
/// 这是单次查询工具，不需要它们。
struct ServerStatusView: View {
    @State private var address: String = ""
    @State private var port: String = "25565"
    @State private var isQuerying = false
    @State private var result: ServerStatusResult?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器地址") {
                    TextField("例如 mc.hypixel.net", text: $address)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("端口（默认 25565）", text: $port)
                        .keyboardType(.numberPad)
                }

                Section {
                    Button {
                        runQuery()
                    } label: {
                        HStack {
                            Spacer()
                            if isQuerying {
                                ProgressView().padding(.trailing, 6)
                                Text("查询中…")
                            } else {
                                Label("查询状态", systemImage: "antenna.radiowaves.left.and.right")
                            }
                            Spacer()
                        }
                    }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isQuerying)
                }

                if let result {
                    Section("结果") {
                        LabeledContent("地址", value: "\(result.host):\(result.port)")
                        LabeledContent("解析 IP", value: result.resolvedIP)
                        if let online = result.online, let max = result.maxPlayers {
                            LabeledContent("在线人数", value: "\(online) / \(max)")
                        }
                        if let proto = result.protocolID, proto > 0 {
                            LabeledContent("协议版本号", value: "\(proto)")
                        }
                        LabeledContent("延迟", value: String(format: "%.0f ms", result.rttMillis))
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("服务器状态")
        }
    }

    private func runQuery() {
        let host = address.trimmingCharacters(in: .whitespaces)
        let portNumber = UInt16(port.trimmingCharacters(in: .whitespaces)) ?? 25565
        guard !host.isEmpty else { return }

        isQuerying = true
        result = nil
        errorMessage = nil

        // 单次查询丢到后台线程，不占用主线程；没有定时器、没有并发池
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let r = try ServerStatus.query(host: host, port: portNumber)
                DispatchQueue.main.async {
                    self.result = r
                    self.isQuerying = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.isQuerying = false
                }
            }
        }
    }
}

#Preview {
    ServerStatusView()
}
