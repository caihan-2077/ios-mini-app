import SwiftUI
import UIKit

struct NetEnumContentView: View {
    @State private var rows: [NEConnection] = []
    @State private var stage = "就绪"
    @State private var summary = "点击「枚举连接」读取内核 TCP/UDP PCB 元数据（只读，不修改内核）"
    @State private var running = false
    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var showLog = false
    @State private var logText = ""
    @State private var shareItem: ShareItem?

    private enum Filter: String, CaseIterable {
        case all = "全部", tcp = "TCP", udp = "UDP"
    }

    private var filtered: [NEConnection] {
        rows.filter { c in
            if filter == .tcp && c.proto != 6 { return false }
            if filter == .udp && c.proto != 17 { return false }
            if query.isEmpty { return true }
            let q = query.lowercased()
            let text = "\(c.proto == 6 ? "tcp" : "udp") \(c.pid) \(c.procName) "
                + "\(c.localAddr):\(c.localPort) \(c.remoteAddr):\(c.remotePort) "
                + "\(Self.stateName(c.tcpState))"
            return text.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button {
                        start()
                    } label: {
                        Label(running ? "枚举中..." : "枚举连接",
                              systemImage: running ? "hourglass" : "network")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(running)

                    Button {
                        exportCSV()
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .disabled(rows.isEmpty)
                }
                .padding(.horizontal)
                .padding(.top, 10)

                Text(stage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.top, 6)

                Text(summary)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.bottom, 6)

                Picker("协议", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                SearchBar(text: $query)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)

                List {
                    ForEach(filtered, id: \.inpAddress) { c in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(c.proto == 6 ? "TCP" : "UDP")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(c.proto == 6 ? Color.blue.opacity(0.18)
                                                             : Color.green.opacity(0.18))
                                    .cornerRadius(3)
                                Text(c.pid > 0 ? "\(c.pid) \(c.procName)" : "PID ?")
                                    .font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                                Spacer()
                                if c.proto == 6 {
                                    Text(Self.stateName(c.tcpState))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            HStack {
                                Text("\(c.localAddr):\(c.localPort)")
                                    .font(.system(.caption, design: .monospaced))
                                Text("→")
                                    .foregroundColor(.secondary)
                                Text("\(c.remoteAddr):\(c.remotePort)")
                                    .font(.system(.caption, design: .monospaced))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("NetEnum")
            .navigationBarItems(trailing: Button("日志") { showLog = true })
            .sheet(isPresented: $showLog) {
                VStack(alignment: .leading) {
                    Text("Documents/NetEnum.log")
                        .font(.headline)
                        .padding()
                    ScrollView {
                        Text(logText.isEmpty ? "（暂无日志）" : logText)
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                    }
                    Button("关闭") { showLog = false }
                        .buttonStyle(.borderedProminent)
                        .padding()
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityView(activityItems: [item.url])
            }
        }
    }

    private func start() {
        guard !running else { return }
        running = true
        rows = []
        stage = "初始化..."
        summary = ""
        NERunEnumeration({ s in
            DispatchQueue.main.async { stage = s }
        }, { result in
            DispatchQueue.main.async {
                running = false
                rows = result.connections
                stage = result.ok ? "完成" : "失败"
                summary = result.summary
                logText = Self.readLog()
            }
        })
    }

    private func exportCSV() {
        var lines = ["proto,pid,process,local_addr,local_port,remote_addr,remote_port,state,inp"]
        for c in rows {
            let state = c.proto == 6 ? Self.stateName(c.tcpState) : ""
            lines.append("\(c.proto == 6 ? "tcp" : "udp"),\(c.pid),"
                + "\(Self.csv(c.procName)),\(Self.csv(c.localAddr)),\(c.localPort),"
                + "\(Self.csv(c.remoteAddr)),\(c.remotePort),\(state),\(String(format: "%#llx", c.inpAddress))")
        }
        let path = NSHomeDirectory() + "/Documents/connections.csv"
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path,
            atomically: true, encoding: .utf8)
        shareItem = ShareItem(url: URL(fileURLWithPath: path))
    }

    private static func csv(_ s: String) -> String {
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func readLog() -> String {
        let path = NSHomeDirectory() + "/Documents/NetEnum.log"
        return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }

    private static func stateName(_ state: Int32) -> String {
        switch state {
        case 0: return "CLOSED"
        case 1: return "LISTEN"
        case 2: return "SYN_SENT"
        case 3: return "SYN_RECV"
        case 4: return "ESTABLISHED"
        case 5: return "CLOSE_WAIT"
        case 6: return "FIN_WAIT_1"
        case 7: return "CLOSING"
        case 8: return "LAST_ACK"
        case 9: return "FIN_WAIT_2"
        case 10: return "TIME_WAIT"
        default: return state < 0 ? "-" : "?\(state)"
        }
    }
}

struct SearchBar: UIViewRepresentable {
    @Binding var text: String

    final class Coordinator: NSObject, UISearchBarDelegate {
        @Binding var text: String
        init(text: Binding<String>) { _text = text }
        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text = searchText
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.placeholder = "过滤地址 / 端口 / PID / 进程名"
        bar.searchBarStyle = .minimal
        bar.delegate = context.coordinator
        return bar
    }
    func updateUIView(_ uiView: UISearchBar, context: Context) {
        if uiView.text != text { uiView.text = text }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems,
                                 applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController,
                                context: Context) {}
}

private struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.path }
}
