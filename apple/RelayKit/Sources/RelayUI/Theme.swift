import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Paper and ink by day, near-black by night, one blue. Values match the web design's style.css.
public enum Theme {
    public static let bg = dynamic(0xF7F6F2, 0x0A0A0A)
    public static let t1 = dynamic(0x0A0A0A, 0xF2F2F0)
    public static let t2 = dynamic(0x4A4A46, 0xA6A6A2)
    public static let t3 = dynamic(0x5E5E5A, 0x8A8A86)
    public static let line = dynamic(0xD9D8D2, 0x262626)
    public static let acc = dynamic(0x2A44E0, 0x3D5AFE)
    public static let panel = dynamic(0xEFEEE9, 0x111111)
    public static let rail = dynamic(0xF4F3EE, 0x0D0D0D)
    /// What you type into.
    public static let box = dynamic(0xFFFFFF, 0x141414)
    public static let fail = dynamic(0xC2452D, 0xE0674F)

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        #if canImport(AppKit)
        Color(nsColor: NSColor(name: nil) { a in color(a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light) })
        #else
        Color(uiColor: UIColor { color($0.userInterfaceStyle == .dark ? dark : light) })
        #endif
    }
    #if canImport(AppKit)
    private static func color(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    private static func installed(_ name: String) -> Bool { NSFont(name: name, size: 12) != nil }
    #else
    private static func color(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    private static func installed(_ name: String) -> Bool { UIFont(name: name, size: 12) != nil }
    #endif

    // The design's own typefaces when they're present, the system's closest match when not.
    private static let hasArchivo = installed("Archivo")
    private static let hasMono = installed("JetBrains Mono")
    /// Text size, set by View > Bigger on the Mac.
    nonisolated(unsafe) public static var scale: CGFloat = 1
    public static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        hasArchivo ? .custom("Archivo", size: size * scale).weight(weight) : .system(size: size * scale, weight: weight)
    }
    public static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        hasMono ? .custom("JetBrains Mono", size: size * scale).weight(weight) : .system(size: size * scale, weight: weight, design: .monospaced)
    }
    public static let ease = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.45)
}

/// The end of a tag: slash, then chevron.
public struct RelayMark: View {
    var size: CGFloat
    public init(size: CGFloat = 15) { self.size = size }
    public var body: some View {
        Canvas { ctx, s in
            // Drawn in the icon's 100-unit grid, cropped to the mark.
            let k = s.height / 70
            ctx.scaleBy(x: k, y: k); ctx.translateBy(x: -17, y: -15)
            let style = StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round)
            var slash = Path(); slash.move(to: .init(x: 24, y: 79)); slash.addLine(to: .init(x: 45, y: 21))
            var chevron = Path(); chevron.move(to: .init(x: 53, y: 53)); chevron.addLine(to: .init(x: 68, y: 66)); chevron.addLine(to: .init(x: 53, y: 79))
            ctx.stroke(slash, with: .color(Theme.t1), style: style)
            ctx.stroke(chevron, with: .color(Theme.acc), style: style)
        }
        .frame(width: size * 58 / 70, height: size)
        .accessibilityHidden(true)
    }
}

/// Big tight lines ending in the blue dot. Set as separate rows because Text can't go below its natural line height.
public struct Headline: View {
    var lines: [String], size: CGFloat
    public init(_ lines: [String], size: CGFloat) { self.lines = lines; self.size = size }
    public var body: some View {
        VStack(alignment: .leading, spacing: -size * 0.26) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                (Text(l) + Text(i == lines.count - 1 ? "." : "").foregroundStyle(Theme.acc)).font(Theme.sans(size, .heavy)).kerning(-size * 0.05).lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(lines.joined(separator: " ")).accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// What an empty text box says. macOS draws a field's own prompt as dark as typed text, so it looked filled in.
    public func hint(_ s: String, _ font: Font, shown: Bool, alignment: Alignment = .leading) -> some View {
        overlay(alignment: alignment) { if shown { Text(s).font(font).foregroundStyle(Theme.t3.opacity(0.75)).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) } }
    }
}

/// Small spaced capitals used for every section heading.
public struct Eyebrow: View {
    var text: String, size: CGFloat, color: Color
    public init(_ text: String, size: CGFloat = 9.5, color: Color = Theme.t3) { self.text = text; self.size = size; self.color = color }
    public var body: some View {
        Text(text.uppercased()).font(Theme.mono(size)).kerning(size * 0.2).foregroundStyle(color)
    }
}

/// The ring-and-dot switch from the Light / Dark control, reused for every small choice.
public struct DotPicker<Value: Hashable>: View {
    var options: [(Value, String)]
    @Binding var selection: Value
    var size: CGFloat
    public init(_ options: [(Value, String)], selection: Binding<Value>, size: CGFloat = 10.5) { self.options = options; _selection = selection; self.size = size }
    public var body: some View {
        HStack(spacing: 10) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Button { selection = value } label: {
                    HStack(spacing: 5) {
                        Circle().fill(on ? Theme.acc : .clear).stroke(on ? Theme.acc : Theme.t3, lineWidth: 1.5).frame(width: 6, height: 6)
                        Text(label).font(Theme.mono(size)).foregroundStyle(on ? Theme.t1 : Theme.t3).fixedSize()
                    }
                    .frame(minHeight: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

public struct SolidButton: ButtonStyle {
    var primary: Bool, height: CGFloat?, tight: Bool
    public init(primary: Bool = true, height: CGFloat? = nil, tight: Bool = false) { self.primary = primary; self.height = height; self.tight = tight }
    @Environment(\.isEnabled) private var enabled
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.sans(13, .semibold))
            .lineLimit(1).padding(.horizontal, tight ? 10 : 14).padding(.vertical, 8).frame(minHeight: height)
            .foregroundStyle(primary ? Theme.bg : Theme.t1)
            .background(primary ? AnyShapeStyle(configuration.isPressed ? Theme.acc : Theme.t1) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .overlay { if !primary { RoundedRectangle(cornerRadius: 8).stroke(configuration.isPressed ? Theme.acc : Theme.line) } }
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            #if os(macOS)
            .contentShape(.focusEffect, .rect(cornerRadius: 8))
            #endif
    }
}

/// Three bars that move while the model works.
public struct Equalizer: View {
    var fast: Bool
    public init(fast: Bool = false) { self.fast = fast }
    @Environment(\.accessibilityReduceMotion) private var still
    public var body: some View {
        Bars(fast: fast, still: still).frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}
