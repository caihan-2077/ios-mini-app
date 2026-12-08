import SwiftUI

/// 液态玻璃的统一封装：iOS 26 用系统的 glassEffect，低版本退回 ultraThinMaterial。
/// 全部玻璃 API 只出现在这一个文件里，方便随 SDK 变化单点修改。
struct GlassSurface: ViewModifier {
    var corner: CGFloat = 22
    var tint: Color? = nil
    var interactive: Bool = false

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
        }
    }

    @available(iOS 26.0, *)
    private var glass: Glass {
        var g: Glass = .regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

extension View {
    func glassSurface(corner: CGFloat = 22, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassSurface(corner: corner, tint: tint, interactive: interactive))
    }
}

/// 胶囊形的选项按钮，选中时带玻璃高亮。
struct GlassPill: View {
    let title: String
    let subtitle: String?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: isOn ? .semibold : .regular))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .opacity(0.65)
                }
            }
            .foregroundStyle(isOn ? Color.white : Color.white.opacity(0.75))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minWidth: 62)
            .background {
                if isOn {
                    Capsule().fill(Color.accentColor.opacity(0.55))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassSurface(corner: 999, tint: isOn ? Color.accentColor.opacity(0.35) : nil, interactive: true)
    }
}
