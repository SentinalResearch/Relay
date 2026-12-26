import RelayCore
import RelayHost
import RelayUI
import SwiftUI

/// What one check did, picture by picture.
struct PicturesPane: View {
    @Environment(Workspace.self) private var workspace
    var id: String, run: CheckRun, check: Int
    @State private var picked: Int?
    @State private var wantsBefore = false
    @State private var image: NSImage?
    @State private var looked = false

    var body: some View {
        let was = workspace.before(run, check, in: id), old = wantsBefore ? was : nil
        let r = old?.run ?? run, c = r.checks[old?.check ?? check], at = min(picked ?? telling(c), c.steps.count - 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                CheckMark(state: c.state)
                Text(c.name).font(Theme.sans(15, .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if was != nil { DotPicker([(true, "Before"), (false, "After")], selection: $wantsBefore, size: 11.5) }
            }.padding(.horizontal, 20).padding(.vertical, 10).frame(minHeight: 44)
            if at >= 0 {
                let s = c.steps[at]
                picture(s, phone: c.phone).padding(.horizontal, 20).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: "\(r.id)/\(s.picture ?? "")") { image = s.picture.flatMap { NSImage(contentsOf: workspace.picture($0, run: r.id, in: id)) }; looked = true }
                steps(c, at).padding(.horizontal, 20).padding(.top, 10)
                facts(c).padding(.horizontal, 30).padding(.top, 10).padding(.bottom, 14)
            } else { Text("This one has no pictures.").font(Theme.sans(13)).foregroundStyle(Theme.t2).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .onChange(of: check) { picked = nil; wantsBefore = false }.onChange(of: run.id) { picked = nil; wantsBefore = false }.onChange(of: wantsBefore) { picked = nil }
    }

    /// The picture that says the most: where it went wrong, or how it ended.
    private func telling(_ c: Check) -> Int { (c.state == .failed ? c.steps.lastIndex { $0.problem != nil } : nil) ?? c.steps.count - 1 }

    private func picture(_ s: Check.Step, phone: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Theme.panel).overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.line) }
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .overlay { GeometryReader { g in if let x = s.x, let y = s.y, let w = s.width, let h = s.height { ring(s, .init(x: x * g.size.width, y: y * g.size.height, width: w * g.size.width, height: h * g.size.height), g.size) } } }
                    .clipShape(.rect(cornerRadius: phone ? 14 : 6)).overlay { RoundedRectangle(cornerRadius: phone ? 14 : 6).stroke(Theme.line) }
                    .padding(phone ? 16 : 10)
                    .accessibilityLabel("The page. \(s.did)\(s.problem.map { ". " + $0 } ?? "")")
            } else { Text("The picture is gone.").font(Theme.sans(13)).foregroundStyle(Theme.t2).opacity(looked ? 1 : 0) }
        }
    }
    private func ring(_ s: Check.Step, _ r: CGRect, _ all: CGSize) -> some View {
        let color = s.problem == nil ? Theme.acc : Theme.fail, low = r.maxY + 32 < all.height
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).stroke(color, lineWidth: 2.5).frame(width: r.width + 8, height: r.height + 8).position(x: r.midX, y: r.midY)
            if let p = s.problem {
                Text(p).font(Theme.sans(12, .semibold)).foregroundStyle(Theme.bg).lineLimit(1).truncationMode(.middle).padding(.horizontal, 9).padding(.vertical, 4)
                    .background(color, in: .rect(cornerRadius: 6)).frame(maxWidth: all.width - 16).position(x: all.width / 2, y: low ? r.maxY + 20 : max(14, r.minY - 20))
            }
        }
    }

    private func steps(_ c: Check, _ at: Int) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(c.steps.enumerated()), id: \.offset) { i, s in
                        Button { picked = i } label: {
                            HStack(spacing: 12) {
                                Text("\(i + 1)").font(Theme.mono(11.5)).monospacedDigit().frame(minWidth: 14, alignment: .leading)
                                Text(s.did).font(Theme.sans(13.5)).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                if s.problem != nil { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.fail).accessibilityLabel("Didn’t work") }
                            }
                            .foregroundStyle(i == at ? Theme.t1 : Theme.t2).padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 32)
                            .background(i == at ? Theme.panel : .clear, in: .rect(cornerRadius: 7)).contentShape(Rectangle())
                        }.buttonStyle(.plain).id(i).help(s.did).accessibilityAddTraits(i == at ? .isSelected : [])
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 192).fixedSize(horizontal: false, vertical: true)
            .onChange(of: at, initial: true) { _, i in proxy.scrollTo(i) }
        }
        .background { Group { Button("") { picked = max(0, at - 1) }.keyboardShortcut(.leftArrow, modifiers: [.option]); Button("") { picked = min(c.steps.count - 1, at + 1) }.keyboardShortcut(.rightArrow, modifiers: [.option]) }.opacity(0).accessibilityHidden(true) }
    }

    private func facts(_ c: Check) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, -10)
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 4) {
                if !c.expect.isEmpty { GridRow { Text("Expected").foregroundStyle(Theme.t2); Text(c.expect).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading) } }
                GridRow {
                    Text("Page errors").foregroundStyle(Theme.t2).fixedSize()
                    Text(c.errors.isEmpty ? "None" : c.errors.prefix(3).joined(separator: "\n")).font(c.errors.isEmpty ? Theme.sans(13.5) : Theme.mono(11.5)).foregroundStyle(c.errors.isEmpty ? Theme.t1 : Theme.fail)
                        .lineLimit(4).help(c.errors.joined(separator: "\n")).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.font(Theme.sans(13.5)).textSelection(.enabled)
        }
    }
}
