import SwiftUI

enum FlowDesign {
    static let ink = Color(red: 0.044, green: 0.047, blue: 0.071)
    static let surface = Color(red: 0.094, green: 0.096, blue: 0.136)
    static let accent = Color(red: 0.76, green: 0.72, blue: 1)
    static let paper = Color(red: 0.97, green: 0.96, blue: 0.93)
    static let themes: [(name: String, low: Color, high: Color)] = [
        ("极光水晶", .orange, accent), ("黑金交响", .orange, .yellow),
        ("赛博霓虹", .pink, .purple), ("星河幻境", .mint, .cyan),
        ("极简白瓷", .gray, .white), ("赤焰熔金", .red, .orange)
    ]
}

struct FlowAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(FlowDesign.ink)
            .padding(.horizontal, 14).frame(minHeight: 50)
            .background(LinearGradient(colors: [Color(red: 0.81, green: 0.8, blue: 1), FlowDesign.accent],
                                       startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 16))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

// Miniature piano-roll motif for palette choices and local MIDI covers.
struct RollMark: View {
    let theme: Int
    var variation = 0

    var body: some View {
        let colors = FlowDesign.themes[theme]
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let bounds = CGRect(origin: .zero, size: size)
            ctx.fill(Path(bounds), with: .color(FlowDesign.ink))
            ctx.fill(Path(bounds), with: .linearGradient(Gradient(colors: [
                colors.high.opacity(0.62), colors.high.opacity(0.11), colors.low.opacity(0.54)
            ]), startPoint: CGPoint(x: w, y: 0), endPoint: CGPoint(x: 0, y: h)))
            for i in 0..<9 {
                let index = (i + variation) % 9
                let y = [0.28, 0.42, 0.58, 0.34, 0.54, 0.70, 0.42, 0.56, 0.27][index]
                let r = CGRect(x: (0.1 + Double(i) * 0.095) * w, y: (y - 0.16) * h,
                               width: w * 0.045, height: (0.19 + Double(index % 3) * 0.1) * h)
                let tint = i > 3 ? colors.high : colors.low
                ctx.fill(Path(roundedRect: r, cornerRadius: w * 0.03),
                         with: .linearGradient(Gradient(colors: [tint.opacity(0.24), tint]),
                                               startPoint: r.origin, endPoint: CGPoint(x: r.minX, y: r.maxY)))
            }
        }.clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
    }
}
