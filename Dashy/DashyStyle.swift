import SwiftUI

/// Dashy design tokens (see design/DESIGN.md). Dark only, flat fills, one accent.
enum DashyColor {
    static let background = Color(red: 0x0C/255, green: 0x0D/255, blue: 0x0E/255)   // Asphalt 0
    static let cell       = Color(red: 0x17/255, green: 0x18/255, blue: 0x1A/255)   // Asphalt 1
    static let raised     = Color(red: 0x22/255, green: 0x24/255, blue: 0x27/255)   // Asphalt 2
    static let sheet      = Color(red: 0x14/255, green: 0x15/255, blue: 0x17/255)
    static let separator  = Color(red: 225/255, green: 230/255, blue: 235/255).opacity(0.12)
    static let label      = Color(red: 0xF1/255, green: 0xF2/255, blue: 0xF3/255)   // Chalk
    static let secondary  = Color(red: 0xA3/255, green: 0xA8/255, blue: 0xAE/255)
    static let tertiary   = Color(red: 0x80/255, green: 0x86/255, blue: 0x8D/255)
    static let record     = Color(red: 0xD9/255, green: 0x3A/255, blue: 0x2F/255)   // Brake red
    static let recordPressed = Color(red: 0xB9/255, green: 0x2F/255, blue: 0x25/255)
    static let caution    = Color(red: 0xE3/255, green: 0xA9/255, blue: 0x3E/255)   // Amber
    static let sign       = Color(red: 0xC8/255, green: 0x23/255, blue: 0x1B/255)   // Speed-limit sign ring only
    static let switchOn   = Color(red: 0x30/255, green: 0xD1/255, blue: 0x58/255)
    static let dim        = Color(red: 0x8E/255, green: 0x93/255, blue: 0x99/255)
}

extension View {
    /// Liquid Glass on iOS 26+, a dark-tinted material before that. Only for chrome that floats over moving content.
    @ViewBuilder
    func dashyGlass<S: Shape>(in shape: S, interactive: Bool = false, darkness: Double = 0.3) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(interactive ? .regular.tint(.black.opacity(darkness)).interactive()
                                         : .regular.tint(.black.opacity(darkness)), in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.16), lineWidth: 0.5))
        }
    }

    /// Groups glass shapes so they blend and share one sampling region (iOS 26+).
    @ViewBuilder
    func dashyGlassGroup(spacing: CGFloat = 12) -> some View {
        if #available(iOS 26, *) { GlassEffectContainer(spacing: spacing) { self } } else { self }
    }
}

/// One-minute ticks that fill as the loop records. The newest tick is brake red.
struct LoopTape: View {
    let count: Int
    let maximum: Int
    var height: CGFloat = 14
    var ink: Color = DashyColor.label

    var body: some View {
        let shown = min(max(maximum, 1), 60)
        let filled = maximum > 60 ? Int((Double(count) / Double(maximum) * Double(shown)).rounded()) : min(count, shown)
        HStack(spacing: 2) {
            ForEach(0..<shown, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < filled ? (i == filled - 1 ? DashyColor.record : ink.opacity(0.85))
                                     : ink.opacity(0.2))
                    .frame(height: i == filled - 1 ? height : height * 0.7)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("Loop")
        .accessibilityValue("\(count) of \(maximum) minutes")
    }
}

/// Full-width actions: red (the one call to action), chalk, or grey.
struct DashyButtonStyle: ButtonStyle {
    enum Kind { case record, neutral, secondary }
    var kind: Kind = .secondary
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(kind == .neutral ? DashyColor.background : (kind == .record ? Color.white : DashyColor.label))
            .background(
                Capsule().fill(kind == .record ? (pressed ? DashyColor.recordPressed : DashyColor.record)
                               : kind == .neutral ? DashyColor.label.opacity(pressed ? 0.8 : 1)
                               : DashyColor.raised.opacity(pressed ? 0.7 : 1))
            )
            .animation(.snappy(duration: 0.18), value: pressed)
    }
}
