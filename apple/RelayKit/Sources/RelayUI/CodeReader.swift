#if os(iOS)
import RelayCore
import SwiftUI

/// Code or a diff with the whole screen to itself. Turn the phone sideways for long lines.
public struct CodeReader: View {
    var title: String, text: String, isDiff: Bool
    public init(title: String, text: String, isDiff: Bool = false) { self.title = title; self.text = text; self.isDiff = isDiff }
    @AppStorage("codeSize") private var size = 13.0
    @AppStorage("codeWraps") private var wraps = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var height
    @State private var copied = false

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(title).font(Theme.mono(13, .medium)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 8)
                icon("textformat.size.smaller", "Smaller") { size = max(9, size - 1) }
                icon("textformat.size.larger", "Larger") { size = min(20, size + 1) }
                icon(wraps ? "arrow.left.and.right" : "text.append", wraps ? "Don’t wrap lines" : "Wrap lines") { wraps.toggle() }
                icon(copied ? "checkmark" : "doc.on.doc", "Copy") { copyText(text); copied = true; Task { try? await Task.sleep(for: .seconds(1.5)); copied = false } }
                icon("xmark", "Close") { dismiss() }
            }
            .padding(.leading, 16).padding(.trailing, 6).frame(height: height == .compact ? 38 : 48)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
            if isDiff { DiffView(change: .init(file: title, patch: text, additions: 0, deletions: 0, status: "")) } else { lines }
        }
        .environment(\.codeStyle, CodeStyle(size: size, wraps: wraps, compact: true))
        .background(Theme.bg).foregroundStyle(Theme.t1)
    }

    private var lines: some View {
        let all = text.components(separatedBy: "\n"), gutter = CGFloat(String(all.count).count) * size * 0.626 + 10
        let longest = all.map { $0.unicodeScalars.reduce(0) { $0 + ($1 == "\t" ? 8 : $1.isASCII ? 1 : 2) } }.max() ?? 0
        return GeometryReader { space in
            ScrollView(wraps ? .vertical : [.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(all.enumerated()), id: \.offset) { i, l in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(i + 1)").foregroundStyle(Theme.t3.opacity(0.7)).frame(width: gutter, alignment: .trailing).accessibilityHidden(true)
                            Text(l.isEmpty ? " " : l).lineLimit(wraps ? nil : 1).fixedSize(horizontal: !wraps, vertical: true).textSelection(.enabled)
                        }.font(Theme.mono(size)).padding(.vertical, 2)
                    }
                }
                .padding(.vertical, 8).padding(.trailing, 12)
                .frame(width: wraps ? space.size.width : max(space.size.width, gutter + 34 + CGFloat(longest) * size * 0.626), alignment: .leading)
                .frame(minHeight: space.size.height, alignment: .top)
            }.defaultScrollAnchor(.topLeading)
        }
    }
    private func icon(_ name: String, _ label: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Image(systemName: name).font(.system(size: 15)).frame(width: 40, height: 38).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(Theme.t2).accessibilityLabel(label)
    }
}
#endif
