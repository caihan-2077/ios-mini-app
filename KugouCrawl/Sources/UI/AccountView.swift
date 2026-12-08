import SwiftUI
import UIKit

struct AccountView: View {
    @EnvironmentObject private var model: AppModel
    @State private var cookieText = ""
    @State private var showCookieEditor = false

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(red: 0.08, green: 0.07, blue: 0.13), .black],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        accountCard
                        loginCard
                        cookieCard
                        diagnosticsCard
                        aboutCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
            }
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.large)
        }
        .onAppear { model.reloadSession() }
    }

    // MARK: 账号

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.2))
                    Image(systemName: model.session.isLoggedIn ? "person.fill" : "person")
                        .font(.system(size: 20))
                        .foregroundStyle(Color.accentColor)
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 3) {
                    Text(model.session.isLoggedIn ? (model.session.nickname.isEmpty ? "已登录" : model.session.nickname)
                         : "未登录")
                        .font(.system(size: 16, weight: .semibold))
                    Text(model.session.isLoggedIn
                         ? "userid \(model.session.userid) · vip \(model.session.vipType.isEmpty ? "-" : model.session.vipType)"
                         : "未登录也能用，只能拿免费曲的 128k")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if model.session.isLoggedIn {
                HStack(spacing: 8) {
                    infoBadge("dfid", model.session.device.dfid.isEmpty ? "-" : model.session.device.dfid)
                    infoBadge("登录于", model.session.loginAt.isEmpty ? "-" : model.session.loginAt)
                }
                Button(role: .destructive) {
                    model.logout()
                } label: {
                    Text("退出登录").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }

    private func infoBadge(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 10, design: .monospaced)).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.white.opacity(0.07)))
    }

    // MARK: 扫码登录

    private var loginCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("扫码登录").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("概念版 / 酷狗")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            if let qr = model.qr, let data = qr.imageData, let image = UIImage(data: data) {
                HStack(spacing: 14) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 132, height: 132)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))

                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.qrStatus)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                            model.qrStatus = "二维码已存相册 → 打开酷狗概念版「扫一扫 → 相册」选它"
                        } label: {
                            Label("存到相册", systemImage: "square.and.arrow.down")
                                .font(.system(size: 12))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .glassSurface(corner: 999, tint: Color.accentColor.opacity(0.35), interactive: true)

                        Button {
                            UIPasteboard.general.string = qr.page
                        } label: {
                            Label("复制二维码页面", systemImage: "link")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                Text(model.qrStatus.isEmpty
                     ? "扫码一次就够，登录态存在本机（等同账号凭证，别外传）"
                     : model.qrStatus)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        model.startLogin()
                    } label: {
                        HStack(spacing: 6) {
                            if model.loggingIn { ProgressView().controlSize(.small) }
                            Text(model.loggingIn ? "等待扫码" : "获取二维码")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.loggingIn)
                    .glassSurface(corner: 16, tint: Color.accentColor.opacity(0.4), interactive: true)

                    if model.loggingIn {
                        Button {
                            model.cancelLogin()
                        } label: {
                            Text("取消").frame(width: 66).padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                        .glassSurface(corner: 16, interactive: true)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }

    // MARK: 自定义 Cookie

    private var cookieCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自定义 Cookie").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(showCookieEditor ? "收起" : "编辑") {
                    cookieText = model.session.customCookie
                    withAnimation(.easeInOut(duration: 0.2)) { showCookieEditor.toggle() }
                }
                .font(.system(size: 12))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            if showCookieEditor {
                TextEditor(text: $cookieText)
                    .font(.system(size: 11, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(height: 96)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.06)))
                HStack(spacing: 10) {
                    Button {
                        model.saveCustomCookie(cookieText)
                        model.appendLog("已保存自定义 Cookie")
                    } label: {
                        Text("保存").frame(maxWidth: .infinity).padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .glassSurface(corner: 14, tint: Color.accentColor.opacity(0.4), interactive: true)

                    Button {
                        model.saveCustomCookie("")
                        cookieText = ""
                    } label: {
                        Text("清空").frame(width: 66).padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .glassSurface(corner: 14, interactive: true)
                }
            } else {
                Text(model.session.customCookie.isEmpty
                     ? "留空则用扫码登录态。需要换号时可直接粘一整条 Cookie。"
                     : "已设置（\(model.session.customCookie.count) 字符），优先于扫码登录态")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }

    // MARK: 诊断

    @State private var showDiagnostics = false

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("诊断日志").font(.system(size: 13, weight: .semibold))
            Text("每次下载的每个阶段都写进 Documents/kugou-run.log；崩溃时信号也会记在里面。闪退后先来这里看最后一行。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    showDiagnostics = true
                } label: {
                    Text("查看日志").frame(maxWidth: .infinity).padding(.vertical, 11)
                }
                .buttonStyle(.plain)
                .glassSurface(corner: 16, tint: Color.accentColor.opacity(0.35), interactive: true)

                ShareLink(item: KGLog.fileURL) {
                    Text("导出").frame(width: 62).padding(.vertical, 11)
                }
                .buttonStyle(.plain)
                .glassSurface(corner: 16, interactive: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
        .sheet(isPresented: $showDiagnostics) {
            DiagnosticsView()
        }
    }

    // MARK: 关于

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("关于").font(.system(size: 13, weight: .semibold))
            aboutRow("下载目录", "Documents/downloads")
            aboutRow("取走文件", "「文件」App → 我的 iPhone → kugou抓取器")
            aboutRow("接口失效", "改 KGConfig.swift 里的 clientver / page_id / KG-THash")
            aboutRow("音质", "standard 128 / high 320 / lossless FLAC / hires 走 FLAC")
            Text("抓下来的音频仅作本地索引与试听，二次分发请按平台条款自行处理。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(corner: 22)
    }

    private func aboutRow(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(key)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 66, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}


struct DiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.system(size: 9, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .textSelection(.enabled)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("诊断日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIPasteboard.general.string = text
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .onAppear { text = KGLog.shared.readLog() }
    }
}
